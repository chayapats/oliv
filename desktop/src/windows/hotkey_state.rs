//! Pure push-to-talk state machine, testable without a Windows desktop.

use std::time::{Duration, Instant};

use crate::ipc::Command;

const VK_RSHIFT: u32 = 0xA1;
const VK_ESCAPE: u32 = 0x1B;

/// A held key repeats (about 30 times a second by default, at the slowest
/// setting every 0.4 s, with Filter Keys' slow repeat every 2 s). When the
/// repeats of a held Right Shift stop and no release follows within this, or
/// within three repeat gaps if that is longer, the release was lost: Windows'
/// Filter Keys prompt (Right Shift held 8 s) takes the key's events, and so can
/// a switch to the secure desktop. The recording must not stay open.
pub(super) const LOST_AFTER: Duration = Duration::from_secs(1);

#[derive(Default)]
pub(super) struct Keys {
    pub(super) held: bool,
    pub(super) cancelled: bool,
    escape: bool,
    /// While Right Shift is held and is the key that repeats: when its last
    /// press or repeat came, and the gap before that repeat. Another key going
    /// down takes the repeat over, so a quiet Right Shift then means nothing.
    repeat: Option<(Instant, Option<Duration>)>,
}

impl Keys {
    /// Returns (command, suppress). Repeats never trigger a second recording.
    pub(super) fn event(
        &mut self,
        key: u32,
        down: bool,
        injected: bool,
        now: Instant,
    ) -> (Option<Command>, bool) {
        if injected {
            return (None, false);
        }
        if key == VK_RSHIFT {
            if !down && !self.held {
                return (None, false);
            }
            let command = if down && !self.held {
                self.held = true;
                self.cancelled = false;
                self.repeat = Some((now, None));
                Some(Command::Start)
            } else if !down && self.held {
                self.held = false;
                self.repeat = None;
                if self.cancelled {
                    None
                } else {
                    Some(Command::Stop)
                }
            } else {
                if let Some((last, _)) = self.repeat {
                    self.repeat = Some((now, Some(now.saturating_duration_since(last))));
                }
                None
            };
            return (command, true);
        }
        if down {
            self.repeat = None;
        }
        if key == VK_ESCAPE {
            if down && self.held {
                self.escape = true;
                let command = if self.cancelled {
                    None
                } else {
                    Some(Command::Cancel)
                };
                self.cancelled = true;
                return (command, true);
            }
            if self.escape {
                if !down {
                    self.escape = false;
                }
                return (None, true);
            }
        }
        (None, false)
    }

    /// True while a lost release could still be noticed: Right Shift is held
    /// and is the key that repeats.
    pub(super) fn watching(&self) -> bool {
        self.held && self.repeat.is_some()
    }

    /// Called now and then while `watching`: Stop when the repeats have
    /// stopped without a release. Only once repeats were seen, so a keyboard or
    /// remote session that never repeats is left to the recording cap.
    pub(super) fn lost(&mut self, now: Instant) -> Option<Command> {
        let (last, Some(gap)) = self.repeat? else {
            return None;
        };
        if !self.held || now.saturating_duration_since(last) < LOST_AFTER.max(gap * 3) {
            return None;
        }
        self.held = false;
        self.repeat = None;
        (!self.cancelled).then_some(Command::Stop)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const REPEAT: Duration = Duration::from_millis(33);

    #[test]
    fn repeats_produce_one_start_and_one_stop() {
        let mut keys = Keys::default();
        let t = Instant::now();
        assert_eq!(
            keys.event(VK_RSHIFT, true, false, t),
            (Some(Command::Start), true)
        );
        assert_eq!(keys.event(VK_RSHIFT, true, false, t + REPEAT), (None, true));
        assert_eq!(
            keys.event(VK_RSHIFT, false, false, t + REPEAT * 2),
            (Some(Command::Stop), true)
        );
        assert_eq!(
            keys.event(VK_RSHIFT, false, false, t + REPEAT * 3),
            (None, false)
        );
    }

    #[test]
    fn escape_cancels_once_and_swallows_its_release() {
        let mut keys = Keys::default();
        let t = Instant::now();
        assert_eq!(keys.event(VK_ESCAPE, true, false, t), (None, false));
        keys.event(VK_RSHIFT, true, false, t);
        assert_eq!(
            keys.event(VK_ESCAPE, true, false, t),
            (Some(Command::Cancel), true)
        );
        assert_eq!(keys.event(VK_ESCAPE, true, false, t), (None, true));
        assert_eq!(keys.event(VK_RSHIFT, false, false, t), (None, true));
        assert_eq!(keys.event(VK_ESCAPE, false, false, t), (None, true));
        assert_eq!(keys.event(VK_ESCAPE, true, false, t), (None, false));
        assert_eq!(
            keys.event(VK_RSHIFT, true, false, t),
            (Some(Command::Start), true)
        );
    }

    #[test]
    fn injected_keys_and_left_shift_pass_through() {
        let mut keys = Keys::default();
        let t = Instant::now();
        assert_eq!(keys.event(VK_RSHIFT, true, true, t), (None, false));
        assert_eq!(keys.event(0xA0, true, false, t), (None, false));
        assert!(!keys.held);
    }

    /// Hold `keys` down from `t` with repeats every `gap` until `until`.
    fn hold(keys: &mut Keys, t: Instant, gap: Duration, until: Duration) -> Instant {
        keys.event(VK_RSHIFT, true, false, t);
        let mut now = t;
        while now + gap <= t + until {
            now += gap;
            assert_eq!(keys.event(VK_RSHIFT, true, false, now), (None, true));
            assert_eq!(keys.lost(now), None);
        }
        now
    }

    /// What the Windows 11 VM showed: Right Shift repeats for 8.6 s, then the
    /// Filter Keys prompt takes the key; no more repeats and no release.
    #[test]
    fn repeats_that_stop_without_a_release_stop_the_recording() {
        let mut keys = Keys::default();
        let t = Instant::now();
        let last = hold(&mut keys, t, REPEAT, Duration::from_millis(8600));
        assert!(keys.watching());
        assert_eq!(keys.lost(last + LOST_AFTER - REPEAT), None);
        assert_eq!(keys.lost(last + LOST_AFTER), Some(Command::Stop));
        assert!(!keys.held && !keys.watching());
        assert_eq!(keys.lost(last + LOST_AFTER * 2), None);
        // The release, if it ever comes, is no second Stop; the next press records.
        assert_eq!(
            keys.event(VK_RSHIFT, false, false, last + LOST_AFTER * 3).0,
            None
        );
        assert_eq!(
            keys.event(VK_RSHIFT, true, false, last + LOST_AFTER * 4).0,
            Some(Command::Start)
        );
    }

    /// What this check no longer lets through: a slow repeat rate is not a
    /// lost release (Filter Keys' own slow repeat can be 2 s apart).
    #[test]
    fn a_slow_repeat_rate_is_waited_for() {
        let mut keys = Keys::default();
        let t = Instant::now();
        let gap = Duration::from_secs(2);
        let last = hold(&mut keys, t, gap, Duration::from_secs(10));
        assert_eq!(keys.lost(last + gap * 3 - REPEAT), None);
        assert_eq!(keys.lost(last + gap * 3), Some(Command::Stop));
    }

    #[test]
    fn no_repeats_at_all_is_left_to_the_recording_cap() {
        let mut keys = Keys::default();
        let t = Instant::now();
        keys.event(VK_RSHIFT, true, false, t);
        assert_eq!(keys.lost(t + Duration::from_secs(60)), None);
        assert!(keys.held);
    }

    /// Another key pressed while Right Shift is held repeats instead of it:
    /// a quiet Right Shift is then no sign of a lost release.
    #[test]
    fn another_key_takes_the_repeat_over() {
        let mut keys = Keys::default();
        let t = Instant::now();
        let last = hold(&mut keys, t, REPEAT, Duration::from_secs(2));
        assert_eq!(keys.event(0x41, true, false, last + REPEAT), (None, false));
        assert_eq!(
            keys.event(0x41, false, false, last + REPEAT * 2),
            (None, false)
        );
        assert!(!keys.watching());
        assert_eq!(keys.lost(last + Duration::from_secs(30)), None);
        assert_eq!(
            keys.event(VK_RSHIFT, false, false, last + Duration::from_secs(30))
                .0,
            Some(Command::Stop)
        );
    }

    #[test]
    fn a_cancelled_recording_is_not_stopped_again() {
        let mut keys = Keys::default();
        let t = Instant::now();
        let last = hold(&mut keys, t, REPEAT, Duration::from_secs(2));
        assert_eq!(
            keys.event(VK_ESCAPE, true, false, last).0,
            Some(Command::Cancel)
        );
        // Escape took the repeat over: nothing to watch, nothing sent.
        assert!(!keys.watching());
        assert_eq!(keys.lost(last + Duration::from_secs(5)), None);
    }
}
