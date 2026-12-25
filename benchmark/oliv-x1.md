<div align="center">

# OLIV X1, measured

How well OLIV hears Thai, and Thai mixed with English. How fast it is, and how much memory it takes.

Measured on 24 and 25 December 2026 with OLIV 0.3.1 and 0.3.2.

[Main README](../README.md) · [อ่านภาษาไทย](../README.th.md) · [Older OLIV versions](README.md)

</div>

## In short

- **Thai mixed with English is where OLIV does best.** On short pieces of Thai YouTube
  it writes the fewest wrong letters of the nine models we tried. It misses about
  a quarter of the English words. The next best one misses 40 to 47 %.
- **On plain Thai it doesn't lead.** On sentences read aloud it is level with the
  good open models. On television it makes more mistakes than several of them.
- **It is quick, on your own Mac.** Half a second for a sentence on an M4 Pro, one
  to three seconds on a MacBook Air with M1 and 8 GB.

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
| **OLIV 0.3.2** | **2.70** | **6.25** |
| Pathumma large-v3 | 2.83 | 5.55 |
| Typhoon Whisper Turbo | 2.95 | 4.65 |
| Qwen3-ASR 1.7B | 3.04 | 6.34 |
| OLIV 0.3.1 | 4.11 | 6.26 |
| Whisper large-v3 | 4.69 | 10.48 |
| Whisper large-v3 Turbo | 9.79 | 15.40 |

OLIV 0.3.1 answered nothing at all to 7 of the 495 read clips, because they were
recorded very quietly. That is what 0.3.2 mends, see [Quiet voices and
noise](#quiet-voices-and-noise). Drawing the clips again at random moves OLIV
0.3.2 between 2.4 and 3.1 on FLEURS, and between 5.8 and 6.7 on TVSpeech.

## Thai mixed with English

There is no public test for this that we know of, so we cut two sets from Thai
YouTube videos: 191 pieces of everyday talk, and 213 pieces that each have
English words in them. Every model heard the same pieces.

| Model | Everyday talk | Mixed pieces | English words missed, everyday talk | English words missed, mixed pieces |
|---|---:|---:|---:|---:|
| **OLIV 0.3.1, the whole app** | **7.1** | **4.5** | **25 %** | **22 %** |
| OLIV's speech model alone | 7.4 | 5.0 | 29 % | 26 % |
| VISAI OpenSpeech | 9.0 | 7.4 | 40 % | 47 % |
| Lomasub-open | 10.8 | 8.3 | 50 % | 53 % |
| PoopeyASR 50M | 11.0 | 9.3 | 61 % | 58 % |
| Typhoon Whisper Turbo | 15.0 | 12.4 | 71 % | 67 % |
| Whisper large-v3 | 15.2 | 10.3 | 45 % | 52 % |
| Pathumma large-v3 | 18.5 | 15.3 | 80 % | 79 % |
| Qwen3-ASR 1.7B | 19.1 | 15.1 | 85 % | 71 % |
| Whisper large-v3 Turbo | 23.5 | 13.4 | 65 % | 51 % |

OLIV 0.3.2 writes the same texts as 0.3.1 on both sets.

"Missed" means the word was not there in English letters. Many models write
English words in Thai letters: ดีพลอย for deploy. That counts as missed here,
though a reader would understand it.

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
- Hesitations, doubled words, and digits against number words count for nobody.

We can't share the clips, because the videos belong to the people who made them. A test with
new sentences and new voices, which OLIV has never met, is being prepared.

## Quiet voices and noise

New in 0.3.2. Before, OLIV judged by loudness alone whether anybody spoke. Now it
listens for a voice, and makes a quiet one louder before the models hear it.

| | OLIV 0.3.1 | OLIV 0.3.2 |
|---|---:|---:|
| Very quiet voice (−50 dB): letters wrong | 89 % | 7 % |
| Very quiet voice (−50 dB): nothing typed | 141 of 153 | 0 of 153 |
| One short word in six seconds of silence: nothing typed | 34 of 138 | 2 of 138 |
| Doors, dogs, traffic, nobody speaking: made-up words typed | 244 of 250 | 23 of 250 |
| Fans, hum, empty rooms: made-up words typed | 75 of 75 | 0 of 75 |

The voices are clips of the four sets above, turned down. The noises come from
[RIRS_NOISES](https://www.openslr.org/28/). We chose the settings on other clips
and other noises than these, except for the last row.

What it doesn't solve: a fan as loud as your voice. Six in ten letters are wrong
then, in both versions, and 0.3.2 types nothing more often (11 of 153 clips,
against 3).

## Speed

From letting go of the key until the text is there, OLIV 0.3.1:

| You spoke for | M4 Pro | MacBook Air M1, 8 GB |
|---|---:|---:|
| under 5 seconds | 0.2–0.4 s | 0.7–1.7 s |
| 5 to 10 seconds | 0.4–0.5 s | 1.7–3.1 s for 7 to 13 seconds |
| 10 to 30 seconds | 0.6–0.8 s | not measured |

M4 Pro: the middle value of each set, 1,012 clips. MacBook Air: 20 clips. The very first sentence
after opening OLIV takes longer, 5.6 s on the MacBook Air.

## Memory

| | In use | Highest |
|---|---:|---:|
| M4 Pro | 2.3–2.6 GB | 2.7–2.9 GB |
| MacBook Air M1, 8 GB | 2.3 GB | 2.5 GB |

After a while without dictating, OLIV gives most of it back. OLIV 0.3.1 kept
about 1 MB for every dictation until you quit it; 0.3.2 doesn't.

## How it was measured

- **The app's own engine.** Every recording went through the same steps as when
  you hold the key: speech model, second listen, tidying, numbers, spelling. No
  personal words were added.
- **Where.** The mixed sets, speed and memory: on a Mac. FLEURS, TVSpeech, and
  quiet voices and noise: OLIV's engine for Linux, with the same models. It gives the same
  text but for rounding: on FLEURS 4.11 against 4.04 on the Mac, on the two mixed
  sets 7.2 and 4.6 against 7.1 and 4.5.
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
