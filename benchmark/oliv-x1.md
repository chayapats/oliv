<div align="center">

# OLIV X1, measured

How well OLIV hears Thai, and Thai mixed with English. How fast it is, and how much memory it takes.

Measured on 24 and 25 December 2026 with OLIV 0.3.1, 0.3.2 and 0.3.3.

[Main README](../README.md) · [อ่านภาษาไทย](../README.th.md) · [Older OLIV versions](README.md)

</div>

## In short

- **OLIV is best at keeping your English in English.** On short pieces of Thai
  YouTube it missed about a quarter of the English words. The next best of the
  nine models we tried missed 40 to 47 %. With those words counted, it wrote the
  fewest wrong letters.
- **Leave the English out, and others hear the Thai part as well or better.**
- **On plain Thai it doesn't lead.** On sentences read aloud it is level with the
  good open models. On television it makes more mistakes than several of them.
- **It is quick, on your own Mac.** Half a second for a sentence on an M4 Pro, one
  to three seconds on a MacBook Air with M1 and 8 GB. After minutes of talking,
  the M4 Pro needs about two seconds, and the MacBook Air four or more.

All numbers are the share of letters that came out wrong. **Lower is better.**

## Plain Thai, checked by others

The recordings and the right answers here come from other people, so this is the
fairest table on this page. The numbers of the other models are the ones
published by [Lomasub](https://huggingface.co/datasets/lomasub/thai_asr_corrected),
who corrected the answers of both sets. We score with their rules. To check that
we do it as they do, we ran their own model through our scoring: 2.52 %, against
the 2.51 % they published.

| Model | Read aloud (FLEURS, 495 clips) | Television (TVSpeech, 570 clips) |
|---|---:|---:|
| Typhoon Whisper large-v3 | **2.38** | 4.21 |
| Lomasub-open | 2.51 | **3.60** |
| **OLIV 0.3.2** | **2.63** | **6.28** |
| Pathumma large-v3 | 2.83 | 5.55 |
| Typhoon Whisper Turbo | 2.95 | 4.65 |
| Qwen3-ASR 1.7B | 3.04 | 6.34 |
| OLIV 0.3.1 | 4.04 | 6.26 |
| Whisper large-v3 | 4.69 | 10.48 |
| Whisper large-v3 Turbo | 9.79 | 15.40 |

OLIV 0.3.1 answered nothing at all to 7 of the 495 read clips, because they were
recorded very quietly. That is what 0.3.2 mends, see [Quiet voices and
noise](#quiet-voices-and-noise). Drawing the clips again at random moves OLIV
0.3.2 between 2.3 and 3.0 on FLEURS, and between 5.8 and 6.7 on TVSpeech.

OLIV 0.3.3 writes the same texts as 0.3.2 for recordings of up to 28 seconds. On
our engine for Linux it comes to 2.69 on FLEURS, as before, and to 6.17 on
TVSpeech, against 6.24. There, 251 of the 570 clips are longer than that.

## Thai mixed with English

There is no public test for this that we know of, so we cut two sets from Thai
YouTube videos: 191 pieces of everyday talk, and 213 pieces that each have
English words in them. Every model heard the same pieces.

| Model | Letters wrong: everyday / mixed | English words missed: everyday / mixed | Thai part only, letters wrong: everyday / mixed |
|---|---:|---:|---:|
| **OLIV 0.3.1, the whole app** | **7.1 / 4.5** | **25 % / 22 %** | 7.3 / 3.2 |
| OLIV's speech model alone | 7.4 / 5.0 | 29 % / 26 % | **5.5** / 3.3 |
| VISAI OpenSpeech | 9.0 / 7.4 | 40 % / 47 % | 5.9 / 3.1 |
| Lomasub-open | 10.8 / 8.3 | 50 % / 53 % | 6.1 / **2.1** |
| PoopeyASR 50M | 11.0 / 9.3 | 61 % / 58 % | 7.1 / 4.0 |
| Typhoon Whisper Turbo | 15.0 / 12.4 | 71 % / 67 % | 6.9 / 3.5 |
| Whisper large-v3 | 15.2 / 10.3 | 45 % / 52 % | 13.6 / 5.6 |
| Pathumma large-v3 | 18.5 / 15.3 | 80 % / 79 % | 8.5 / 3.4 |
| Qwen3-ASR 1.7B | 19.1 / 15.1 | 85 % / 71 % | 9.1 / 4.4 |
| Whisper large-v3 Turbo | 23.5 / 13.4 | 65 % / 51 % | 19.7 / 8.6 |

OLIV 0.3.2 and 0.3.3 write the same texts as 0.3.1 on both sets.

"Missed" means the word was not there in English letters. Many models write
English words in Thai letters: ดีพลอย for deploy. The first two columns count that
as wrong, though a reader would understand it. The third column takes anything
for an English word, and so looks at the Thai around it only. There, tidying
costs the whole app some points: hesitations and doubled words that it takes out
count as wrong in that column, and in no other.

**Read this table with care.** We have an advantage in it:

- We used these two sets to choose between versions of OLIV. No clip was used for
  training, and we left out every clip that shares a tenth or more of its text
  with our training speech. But a set you choose with always looks a little too
  good.
- The other models only turn speech into text. OLIV has a second model that
  listens again and tidies the text. The row "speech model alone" is the like
  for like comparison.
- The right answers for the mixed pieces are the videos' own captions. Those for
  everyday talk were settled by comparing five transcripts, one of them from an
  OLIV speech model, not by a person listening. Unclear clips were dropped.
- In the first two columns, hesitations, doubled words, and digits against number
  words count for nobody.

We can't share the clips, because the videos belong to the people who made them. A test with
new sentences and new voices, which OLIV has never met, is being prepared.

## Quiet voices and noise

New in 0.3.2. Before, OLIV judged by loudness alone whether anybody spoke. Now it
listens for a voice, and makes a quiet one louder before the models hear it.

| | OLIV 0.3.1 | OLIV 0.3.2 |
|---|---:|---:|
| Very quiet voice (−50 dB): letters wrong | 89 % | 6 % |
| Very quiet voice (−50 dB): nothing typed | 141 of 153 | 0 of 153 |
| One short word in six seconds of silence: nothing typed | 34 of 138 | 1 of 138 |
| Doors, dogs, traffic, nobody speaking: made-up words typed | 244 of 250 | 24 of 250 |
| Fans, hum, empty rooms: made-up words typed | 75 of 75 | 0 of 75 |

The voices are clips of the four sets above, turned down. The noises come from
[RIRS_NOISES](https://www.openslr.org/28/). We chose the settings on other clips
and other noises than these, except for the last row. One late correction, for
the rumble of a car, was checked on all of them.

What it doesn't solve:

- **A fan as loud as your voice.** Six in ten letters are wrong then, in both
  versions, and 0.3.2 types nothing more often (10 of 153 clips, against 3).
- **A rumble much louder than your voice.** A third of the letters are wrong at
  10 dB more, and 0.3.2 types nothing for 9 of 183 clips, against 2.

## Long dictations

New in 0.3.3. Before, OLIV wrote nothing until you let go, and a recording of more
than 28 seconds was tidied without a second listen. Now it writes while you
speak, in parts that end where you pause, and listens to every part again. Only on
a slow Mac may the last part go without.

| | OLIV 0.3.2 | OLIV 0.3.3 |
|---|---:|---:|
| Television, 107 recordings of 30 seconds to 5 minutes: letters wrong | 9.5 % | 8.9 % |
| The same: English words missed | 46 % | 35 % |
| Thai mixed with English, 35 recordings of 45 seconds to 3½ minutes: letters wrong | 6.5 % | 5.4 % |
| The same: English words missed | 29 % | 24 % |

Not every text got better. Of the television recordings 46 did, and 23 got worse.

We know of no public set of long Thai dictations with right answers, so we made
our own: neighbouring clips of TVSpeech, joined again, and pieces of our mixed
set, one after the other. We looked at these recordings while we built 0.3.3, so
the numbers may be a little too good. Television ran on a Mac, the mixed ones on
OLIV's engine for Linux.

## Speed

From letting go of the key until the text is there, the middle value:

| You spoke for | M4 Pro | MacBook Air M1, 8 GB |
|---|---:|---:|
| up to 5 seconds | 0.3 s | 0.7–1.7 s |
| 5 to 10 seconds | 0.5 s | 1.7–3.1 s for 7 to 13 seconds |
| 10 to 20 seconds | 0.8 s | not measured |
| 20 to 28 seconds | 1.5 s | about 9 s |
| 28 to 40 seconds | 1.4 s (0.3.2: 2.0 s) | 8.5 s (0.3.2: 9.2 s) |
| 40 seconds to a minute | 1.7 s (0.3.2: 3.1 s) | 4.9 s (0.3.2: 9.2 s) |
| 1 to 2 minutes | 1.4 s (0.3.2: 5.2 s) | 4.4 s (0.3.2: 14.8 s) |
| 2 to 5 minutes | 1.6 s (0.3.2: 14.4 s) | about 3.6 s (0.3.2: 38 and 67 s) |

Up to 28 seconds: M4 Pro with OLIV 0.3.2, 643 clips, and 0.3.1 and 0.3.3 are just
as quick. MacBook Air with OLIV 0.3.1, 20 clips, the quickest and the slowest; the
9 seconds are from two recordings with 0.3.3.
Above that: OLIV 0.3.3, on the M4 Pro with the 107 television recordings, on the
MacBook Air with 37 recordings, but only three of them of 1 to 2 minutes and two
that were longer. They are fast talk without a break. If you pause to think, OLIV
gets further ahead.

**Where a MacBook Air with M1 is slow.** Half a minute of fast talk takes it
about nine seconds, because there was no time to work ahead. When a model gets
stuck on a word, or writes on and on, it took up to 22 seconds. 0.3.3 changes
neither. The very first sentence after opening OLIV takes longer too, 5.6 s.

## Memory

| | In use | Highest |
|---|---:|---:|
| M4 Pro, OLIV 0.3.2, 495 dictations in a row | 2.3–2.5 GB | 2.7 GB |
| M4 Pro, OLIV 0.3.3, dictations of up to 5 minutes | 2.6 GB | 2.9 GB |
| MacBook Air M1, 8 GB, OLIV 0.3.1 | 2.3 GB | 2.5 GB |

After a while without dictating, OLIV gives most of it back. OLIV 0.3.1 kept
1 MB or more of every dictation until you quit it; later versions don't. Long
dictations took just as much with 0.3.2.

## How it was measured

- **The app's own engine.** Every recording went through the same steps as when
  you hold the key: speech model, second listen, tidying, numbers, spelling. No
  personal words were added.
- **Where.** On a Mac, but for three things: TVSpeech with 0.3.1 and 0.3.3, quiet
  voices and noise, and the long mixed recordings. Those ran on OLIV's engine for
  Linux, with the same models. It gives the
  same text but for rounding: with 0.3.2, 2.69 on FLEURS against 2.63 on the Mac,
  and 6.24 on TVSpeech against 6.28.
- **Letters wrong** is the character error rate. FLEURS and TVSpeech: the average
  over clips, by Lomasub's rules, taking the better of the corrected and the
  original answer. Mixed sets: all clips together.
- **The other models** in the mixed table were set to Thai where they allow it, and
  otherwise ran as their makers publish them.
- **Not on this page:** other dictation apps, and services on the internet.

## Whose recordings

[FLEURS](https://huggingface.co/datasets/google/fleurs) by Google (CC BY 4.0).
[TVSpeech](https://huggingface.co/datasets/typhoon-ai/TVSpeech) by Typhoon, SCB 10X (CC BY).
[Corrected answers](https://huggingface.co/datasets/lomasub/thai_asr_corrected)
for both by Lomasub (CC BY 4.0).

Found a mistake, or have a set we should try? [Tell us](https://github.com/chayapats/oliv/issues/new/choose).
