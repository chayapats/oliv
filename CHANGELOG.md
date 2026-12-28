# Changelog

What changed in OLIV, for the people who use it. The format loosely follows
[Keep a Changelog](https://keepachangelog.com/). `scripts/release.sh` puts the
section of the version it builds into the update window and on the release page,
so keep entries short and free of jargon. Headings, bullets, **bold**, links and
`code` work there. New entries go under `## [Unreleased]`.

## [0.3.3] — 2026-12-27

**สวัสดี!** พูดยาวเป็นนาที ๆ ก็ได้แล้ว OLIV เขียนไปพร้อมกับที่คุณพูด ปล่อยปุ่มแล้วรอแป๊บเดียว
ถ้ามาจาก 0.2.2 หลังอัปเดตต้องโหลดเพิ่ม 4.0 GB ครั้งเดียวก่อนถึงจะพิมพ์ได้ เลือกตอนเน็ตดี ๆ นะ

**Hello!** Talk for minutes if you like. OLIV now writes while you speak, so there
is little left to wait for when you let go.

- **Long dictations, short waits.** After two minutes or more of talking, OLIV
  needed about 14 seconds for the text on an M4 Pro. Now it needs 2. On a MacBook
  Air with M1, a minute of talking took 11 seconds. Now it takes 5.
- **Long dictations, better text.** Past 28 seconds, OLIV tidied your words without
  listening to you a second time, and past a minute and a half it often gave up.
  Now a long dictation gets the same care as a short one, and more of your English
  stays in English.
- **Say it again, it's fine.** One sentence said two or three times in a row could
  take five times as long as any other. And a word that got stuck and repeated
  itself could cost you the whole text.
- **Change your mind, keep the change.** After "ขอลาเต้เย็นหนึ่งแก้ว เปลี่ยนเป็นนมโอ๊ต"
  the oat milk could be missing from the text. Now OLIV checks that what you change
  to is there, and if it isn't, types what you said.
- **Change one thing, keep the rest.** After "ถ่ายรูปรับปริญญาที่คณะตอนเจ็ดโมงเช้า
  เปลี่ยนเป็นที่สวนริมน้ำ" the hour was gone along with the place. Now OLIV checks that
  what you didn't change is still there. And more of your corrections are made,
  whether you say เอ้ย, ไม่ใช่สิ, เปลี่ยนใจ or "I mean".
- **A busy Mac holds you up once.** When your Mac was too busy to finish a text,
  the next one had to wait for it too.

### Coming from 0.2.2?

- **One download of 4.0 GB, one time only.** OLIV can't type on your Mac until
  it's there, so pick a moment with good internet and about 5 GB of free space.
- **Your words, keys and settings stay.** Everything that's new is in the
  [notes of 0.3.0](https://github.com/chayapats/oliv/releases/tag/v0.3.0).

## [0.3.2] — 2026-12-25

**สวัสดี!** พูดเบา ๆ OLIV ก็ได้ยินแล้ว และเสียงพัดลมหรือเสียงหมาเห่าจะไม่ค่อยกลายเป็นคำแปลก ๆ อีก
ถ้ามาจาก 0.2.2 หลังอัปเดตต้องโหลดเพิ่ม 4.0 GB ครั้งเดียวก่อนถึงจะพิมพ์ได้ เลือกตอนเน็ตดี ๆ นะ

**Hello!** OLIV now hears you when you speak softly, and rarely takes a noise for
a word.

- **Speak softly, OLIV still hears you.** A quiet voice, or one short word in a
  long hold, often gave no text at all. Now OLIV listens for a voice, even a very
  quiet one, and makes it louder before it writes.
- **A noise is not a word.** Hold the key without speaking next to a fan, a dog or
  a keyboard, and OLIV used to type "อืม" or "อันนี้ อันนี้". Now it types nothing nine
  times out of ten, and tells you that it heard no voice.
- **Uses less memory over a long day.** OLIV kept every recording in memory until
  you quit it, 1 MB or more each. Now it lets go of them right away.

### Coming from 0.2.2?

- **One download of 4.0 GB, one time only.** OLIV can't type on your Mac until
  it's there, so pick a moment with good internet and about 5 GB of free space.
- **Your words, keys and settings stay.** Everything that's new is in the
  [notes of 0.3.0](https://github.com/chayapats/oliv/releases/tag/v0.3.0).

## [0.3.1] — 2026-12-24

**สวัสดี!** อัปเดตเล็ก ๆ ให้ OLIV ฟังทันตั้งแต่คำแรก
ถ้ามาจาก 0.2.2 หลังอัปเดตต้องโหลดเพิ่ม 4.0 GB ครั้งเดียวก่อนถึงจะพิมพ์ได้ เลือกตอนเน็ตดี ๆ นะ

**Hello!** A small update, so that OLIV hears you from your very first word.

- **No more lost first words.** OLIV now starts listening as soon as you hold the
  key. On macOS 27, its very first try could take three seconds and miss your
  whole sentence. On older versions, it started a little late every time. There
  it still needs a moment while your Mac plays music or video.
- **Say your first sentence in any app.** The button "Start using OLIV" stayed
  grey if you tried OLIV in another app first.
- **On macOS 27, "Ignore sound from this Mac" waits for you.** That part of macOS
  27 gave OLIV no sound at all on the Mac we tested. OLIV turns other sound down
  while you speak instead. To try it anyway, turn the switch off and on again in
  Settings.

### Coming from 0.2.2?

- **One download of 4.0 GB, one time only.** OLIV can't type on your Mac until
  it's there, so pick a moment with good internet and about 5 GB of free space.
- **Your words, keys and settings stay.** Everything that's new is in the
  [notes of 0.3.0](https://github.com/chayapats/oliv/releases/tag/v0.3.0).

## [0.3.0] — 2026-12-24

**สวัสดี!** OLIV มี OLIV X1 ของตัวเองแล้ว และทุกอย่างอยู่ในหน้าต่างเดียว
หลังอัปเดตต้องโหลดเพิ่ม 4.0 GB ครั้งเดียวก่อนถึงจะพิมพ์ได้ เลือกตอนเน็ตดี ๆ นะ
ส่วนคำที่สอนไว้และการตั้งค่าเดิมยังอยู่ครบ อยากได้หน้าต่างภาษาไทย กด **ไทย** เหนือตัวมะกอก

**Hello!** OLIV now listens with its very own **OLIV X1**, and everything is in
one window.

### Before you update

- **One download of 4.0 GB, one time only.** OLIV can't type on your Mac until
  it's there, so pick a moment with good internet and about 5 GB of free space.
  If the internet drops, it picks up where it left off.
- **Your words, keys and settings stay.** The Dictionary is now called My words.
- **Groq and the list of speech engines are gone.** OLIV X1 does it all on your
  Mac, and no sound goes to Groq any more. If you saved a Groq key, it's still
  in Keychain Access: search for `com.oliv.app` and delete `groq-api-key`.
- **Older files can go.** Once OLIV X1 is there, remove them in Settings ›
  Advanced. If they take the room it needs, OLIV offers to remove them first.

### New

- **OLIV X1.** Made for Thai mixed with English. Nothing to choose or set up.
- **One window.** Home shows if OLIV is ready, what's missing, and your last 10
  texts until you quit.
- **English or Thai.** OLIV opens in English. Click **ไทย** above the olive when
  it first opens, or later at the bottom left of the window.
- **Fix a word once.** Press Fix a word next to a recent text, and OLIV remembers
  it for next time.
- **Speak Thai, type English.** Switch it on in Voice commands and hold the
  second key it shows you.
- **See your words while you speak,** in the small bar on the screen.
- **Names on your screen, spelled right.** Off at first, in Settings › Advanced.
  OLIV looks at the window you're typing in while you speak. It saves and sends
  nothing.
- **Report a wrong text** in Settings › Advanced. You see and edit everything
  before it goes to GitHub, and it never includes sound.
- **Have an OLIV API server?** OLIV tests it before using it. If it can't be
  reached, your recording is kept until you quit, so you can try again.

### Better

- The last word is no longer cut off when you let go a little early.
- Long dictations are typed whole, and much sooner.
- A phrase that gets lost while the text is tidied is put back.
- Short Thai sentences are no longer turned into English.
- "วันที่สามสิบเอ็ด" is the 31st, and "มีสองข้อ ข้อแรก" keeps both words.
- When OLIV isn't sure of an amount or a name, it stays as you said it:
  "2 หมื่นห้า" no longer becomes "2 15000", and บางแสน stays บางแสน.
- The small bar appears on the desktop you're on, also after an app was full
  screen, and no longer keeps your Mac busy while it's hidden.
- Your volume comes back when headphones connect or disconnect while you speak.
- The details you copy for support no longer contain your account name.

## [0.2.2] — 2026-10-28
- **Your Dictionary understands Thai spellings.** Thai names and terms in your
  Dictionary now fix near-miss spellings (บางแคร์ → บางแค, พงศ์ → พงษ์), and a
  name you add in English replaces its Thai spelling (คลองเตย → Khlong Toei).
  On a public Thai benchmark, listed names were recognized 63% of the time
  instead of 46%.
- **Fewer wrong substitutions with long lists.** All-caps words (tickers,
  brands) no longer replace everyday Thai words, and words that mix Thai and
  English or use accented letters no longer match fragments of other words.
  Dictation with an empty Dictionary is unchanged.

## [0.2.1] — 2026-10-27
- **One Dictionary for your words.** Vocabulary and Replacements are now a
  single Dictionary: a word, plus an optional correction for what you say or
  what OLIV mishears. Star the words that matter most, turn entries on/off,
  search, bulk delete, and import/export CSV. Your existing lists move over
  automatically; replacements a dictionary entry can't hold (long snippets,
  symbols) stay as "Older snippets" and keep working.
- **Synced across devices.** With the OLIV API, the Dictionary is kept on your
  server and shared with your other devices; edits made offline sync later.
- **Smarter matching.** Corrections ignore letter case and never cut a Thai word
  in half; "SHA สองห้าหก" becomes SHA256 for a word like `SHA256`; and if the
  cleanup model rewrites one of your words (e.g. spells a Thai name in English),
  OLIV keeps your spelling.
- **Suggestions you approve.** Turn on suggestions and OLIV notices when you undo
  a dictation and say it again, or when a newly added word was misheard before.
  Nothing is added until you approve it.
- OLIV API dictation survives a server restart without an error.

## [0.2.0] — 2026-10-11
- **A 5× smaller download, and no Python inside.** Text processing and API
  requests run on a shared Rust core; on-device Whisper and Gemma run with
  native MLX. The installer shrinks from about 123 MB to about 26 MB, and the
  models you already downloaded keep working offline.
- **Redesigned Settings.** A resizable window with searchable sidebar navigation,
  clear sections for shortcuts, audio, engines and cloud services, and consistent
  cards in light and dark mode. Replacements can be edited; model storage includes
  alternative engines and individual download controls.
- **Push-to-talk responds immediately.** Microphone setup runs in the background
  while the indicator shows that it is getting ready. Releasing during setup
  cancels that recording. Failed echo-cancellation routes are remembered across
  launches, avoiding repeated slow setup; toggle Cancel speaker echo off and on
  to retry. Changing devices or macOS also gives echo cancellation a fresh attempt.
- **Know where dictation runs.** The menu, recording indicator and Settings
  show On-device or Cloud with the engine name. The last result shows the
  engine actually used, including Groq's fallback to local transcription.
- **OLIV API engine (opt-in).** Use your own API URL and individual key for
  server transcription and cleanup without downloading local models. Keys live
  in macOS Keychain. Recordings are capped at two minutes; rate limits show a
  wait notice and requests are never automatically resent. Spoken formatting
  commands and saved-audio retry are not available with this engine yet.

## [0.1.11] — 2026-08-10
- **Tech jargon comes back as real English more reliably.** Dense Thai
  syllable-soup from speech-to-text (load balancer, OpenTelemetry, nginx,
  MongoDB, unit test, and similar) is restored more often instead of staying
  garbled or getting dropped by cleanup. Everyday Thai, spoken numbers, and
  format commands stay as they were.

## [0.1.10] — 2026-07-26
- **Music stops ending up in your dictation.** Holding push-to-talk while
  something played on the Mac's own speakers used to put that sound into the
  recording, and it cost twice over: OLIV would invent text out of the music —
  whole confident sentences nobody said — and the words you actually spoke came
  out worse for being buried under it. OLIV now subtracts what your Mac is
  playing from what the mic hears, and briefly dips the volume while you hold
  the key, putting it back the moment you let go. Both are on by default and
  live in Settings › General ("Cancel speaker echo" and "Lower other audio
  while dictating"). Your own volume is left alone if you reach for it
  mid-sentence, and Bluetooth headphones keep their full-quality audio.

## [0.1.9] — 2026-07-19
- **Settings scroll properly again.** As OLIV gained options, the General and
  Cleanup tabs grew taller than the Settings window, so the controls at the top
  and bottom — the push-to-talk key, Launch at login, the list of verbatim
  apps — were cut off with no way to scroll to them. Every tab now scrolls, so
  nothing is out of reach, and the "Push-to-talk key" row lines up with the
  other labelled rows.

## [0.1.8] — 2026-07-18
- **Spoken numbers and repeated words come out tidy.** Say a number and OLIV
  writes it in digits — "สี่สิบห้า" becomes 45, and version numbers like
  "สองจุดสี่จุดหนึ่ง" become 2.4.1. A word you stretch for emphasis becomes the
  proper Thai form with ๆ ("มากมาก" → "มากๆ"), which also cleans up the times
  speech-to-text echoes a word two or three times. Small counts and number
  words inside everyday phrases (ครั้งหนึ่ง, ขอสองแก้ว) are left alone. On by
  default — switch it off in Settings › Cleanup ("Format numbers & repeated
  words") if you'd rather keep everything spelled out.
- **Ready to dictate sooner after you open OLIV.** OLIV now gets speech
  recognition ready first and warms up the cleanup model quietly in the
  background, so you can start talking about 2.5× sooner after launch instead
  of waiting for everything to finish loading.

## [0.1.7] — 2026-07-13
- **Dictation no longer goes silently missing.** If you spoke a short sentence
  while holding the key for a while, OLIV could decide the whole clip was
  silence and type nothing at all — no text, no error, no clue. It now looks for
  speech anywhere in the clip instead of averaging the whole thing, so a short
  sentence inside a long hold is heard.
- **Choose your microphone** (Settings › General). OLIV used to record from
  whatever macOS called the default input — and macOS quietly makes paired
  AirPods the default the moment you connect them. That cost you the first
  second of every sentence (a Bluetooth mic takes up to 3 seconds to wake, and
  it sends pure silence meanwhile) and dropped your music to call quality while
  you dictated. OLIV now uses the **built-in mic by default** and stays there:
  you can wear AirPods to listen, and your music keeps its full quality while
  you talk. Pick a different mic any time — Settings warns you which ones cost
  you audio quality.
- **The mic is never mistaken for the message.** While a Bluetooth mic is still
  waking up, the pill now says "Getting the mic ready" instead of pretending to
  record, and if the mic never wakes at all OLIV tells you so — rather than
  looking exactly like you said nothing.

## [0.1.6] — 2026-07-11
- **Recording indicator in OLIV's colors:** the waveform while you speak and
  the "Transcribing…" dots are now OLIV's olive green instead of the system
  blue — matching the app's branding (and the demo on the site).

## [0.1.5] — 2026-07-11
- **Recent transcripts in the menu:** a new "Recent…" submenu keeps your last
  10 dictations, so text that landed in the wrong window (or got replaced on
  the clipboard) is one click away — click an entry to copy it back, then ⌘V.
  Kept in memory only: nothing is saved to disk, quitting clears the list, and
  you can turn it off in Settings › General (which also clears it immediately).
- **Last-dictation stats:** the menu now shows a small line like
  "Last: 1.4s · 38 chars" after each dictation — how long it took and how much
  text was pasted, at a glance.
- **Copy Diagnostics:** a new menu item copies a plain-text support report
  (version, macOS, engine, settings, permissions, model status) to the
  clipboard — one paste answers "what's your setup?" when reporting a problem.
  It never includes your transcripts or your cloud API key.
- **Interrupted downloads are detected:** a model download that was cut off
  midway no longer counts as installed (which made the first dictation fail) —
  OLIV now checks the model's files are actually complete and offers the
  download again.
- **Download progress in Settings › General:** the engine-download row shows a
  real progress bar instead of a spinner.
- **Settings window opens in front** instead of hiding behind other windows.

## [0.1.4] — 2026-07-11
- **Engine picker knows what's downloaded:** Settings › General now marks speech
  engines whose model isn't on your Mac as "(not downloaded)" and offers a
  one-click download with live progress — instead of the first dictation
  failing with a generic error.
- **Switching engines frees memory:** changing the STT engine now releases the
  previous model's memory before loading the new one, so a switch no longer
  holds two models at peak.
- **10-minute recording ceiling:** a single hold is now capped at 10 minutes
  (far beyond any real utterance — this guards against a stuck key). Hitting
  the cap shows a notice instead of silently cutting the audio.
- **Sturdier audio teardown:** one wedged microphone shutdown can no longer slow
  down every later dictation.
- **Small fixes:** the Setup window stops its background polling once closed;
  the release pipeline now refuses to build with incomplete code signing.

## [0.1.3] — 2026-07-11
- **Update feed moved to OLIV's main repository** (github.com/chayapats/oliv) —
  downloads and future updates now live in one place. No functional changes.

## [0.1.2] — 2026-07-10
- **Better speech model:** OLIV now uses Typhoon Whisper Turbo for speech plus a
  smaller Gemma-E2B cleanup pass — more accurate on unfamiliar English/tech terms
  and about half the size of the previous model.
- **No more stray characters on silence:** pressing the push-to-talk key without
  speaking no longer types random (often Chinese) characters.
- **Fixed a freeze on quit:** the app could hang (“not responding”) when quitting
  right after granting a permission — it now quits instantly.
- **Fixed “transcribing…” hanging forever:** models load fully offline, so a slow
  or unreachable network can no longer stall a dictation.
- **Custom vocabulary:** a new Settings › Vocabulary list of your terms (names,
  jargon, product names, acronyms). OLIV biases recognition toward them, so a
  word it kept mishearing is transcribed right from the start — unlike
  Replacements, which only rewrite text after the fact.
- **Spoken formatting commands (opt-in):** say “new line / ขึ้นบรรทัดใหม่”,
  “new paragraph / ย่อหน้าใหม่”, or “bullet point” to insert line breaks. Off by
  default (Settings › Cleanup) since a command phrase can also be real text.
- **You now see when something goes wrong:** if a dictation can’t be transcribed,
  or the text can’t be pasted (missing Accessibility, or a password field is
  focused), OLIV shows a brief notice and leaves the text on the clipboard for a
  manual ⌘V — instead of silently dropping it.

## [0.1.1] — 2026-07-08
- OLIV now has an app icon (the olive + voice-wave mark) — in Finder, in the
  permission dialogs, and on the disk image.
- New drag-to-install disk image: a proper installer window with a background,
  an arrow to the Applications folder, and the OLIV volume icon.

## [0.1.0] — 2026-07-07
- First self-contained OLIV.app: fully local Thai + English push-to-talk
  dictation on Apple Silicon (embedded CPython sidecar — MLX Whisper for speech
  plus a Gemma-4 de-transliteration cleanup pass; no cloud unless you opt in).
- Menu-bar app: hold the push-to-talk key, speak, release, and the text is
  pasted at the cursor in any app.
- Auto-updates via Sparkle: automatic background checks plus a "Check for
  Updates…" menu item; updates are EdDSA-signed.
- Hardened runtime enabled (mic entitlement for capture; JIT/library-validation
  exceptions scoped to the embedded interpreter) — notarization-ready.
