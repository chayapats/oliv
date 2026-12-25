---
license: cc-by-sa-4.0
language:
  - th
  - en
library_name: mlx
pipeline_tag: automatic-speech-recognition
base_model:
  - typhoon-ai/typhoon-whisper-turbo
  - google/gemma-4-E2B-it
datasets:
  - espnet/yodas2
  - espnet/yodas3.1
  - openslr/librispeech_asr
  - nectec/LOTUSDIS
  - airesearch/scb_mt_enth_2020
  - Helsinki-NLP/opus-100
tags:
  - mlx
  - speech-recognition
  - dictation
  - thai
  - code-switching
  - whisper
  - gemma4
  - on-device
---

# OLIV X1

OLIV X1 turns spoken Thai, English, and Thai mixed with English into clean written text on an Apple Silicon Mac. It is the model inside [OLIV](https://github.com/chayapats/oliv), a free, open-source dictation app.

It works in two steps. A speech model writes a first draft. A small language model then listens to the same recording, reads the draft, and writes the final text: it fixes misheard words, writes English words in English, removes fillers and adds punctuation.

**ภาษาไทย:** OLIV X1 คือโมเดลพิมพ์ด้วยเสียงสำหรับภาษาไทย ภาษาอังกฤษ และไทยปนอังกฤษ ทำงานบน Mac ที่ใช้ชิป Apple Silicon โมเดลเสียงจะถอดคำพูดเป็นร่างก่อน จากนั้นโมเดลภาษาขนาดเล็กจะฟังเสียงเดิมอีกครั้งแล้วเขียนเป็นข้อความที่อ่านง่าย วิธีใช้ที่ง่ายที่สุดคือแอป OLIV ซึ่งดาวน์โหลดโมเดลให้เอง (4.0 GB) ควรอ่านทวนข้อความก่อนใช้งานทุกครั้ง โดยเฉพาะชื่อคนและตัวเลข

## Files

| Folder | What it does | Built from | Size |
|---|---|---|---|
| `speech/` | Writes the first draft from the recording | Typhoon Whisper Turbo (Whisper large-v3-turbo), 4-bit | 0.46 GB |
| `polisher/` | Writes the final text | Gemma 4 E2B, 4-bit | 2.93 GB |
| `hearing/` | Lets the polisher listen to the recording | Audio encoder of Gemma 4 E2B, bfloat16 | 0.61 GB |

The ten model files total 4,003,594,557 bytes. All weights are MLX safetensors.

`iphone/` holds the same model a second time, in the formats of OLIV's iPhone app: the speech model for Core ML (8-bit), and the polisher and its hearing as GGUF for llama.cpp (4-bit and 8-bit). It has 15 files, 4,034,472,351 bytes. On a Mac or a server you do not need it. The licence and the credits below cover it as well.

## How to use it

**In the OLIV app.** OLIV 0.3.0 or later for macOS 14 or later on Apple Silicon downloads the model for you and checks every file.

**In your own software or on your own server.** Download the files:

```bash
hf download chayapats/oliv-x1 --local-dir oliv-x1 --exclude "iphone/*"
```

- `speech/` is a Whisper model in the format of [mlx-whisper](https://github.com/ml-explore/mlx-examples/tree/main/whisper). Its `config.json` has one extra key, `shortest_window`, that OLIV uses: this model was also trained on audio windows shorter than Whisper's usual 30 seconds, down to that many seconds. mlx-whisper 0.4.3 stops at a key it does not know, so delete that line first.
- `polisher/` and `hearing/` are one Gemma 4 E2B model kept in two places. `hearing/audio.safetensors` holds the audio encoder. OLIV's own Swift code, in the [OLIV repository](https://github.com/chayapats/oliv), joins them. We have not tested this pair in other tools.

## Languages

Thai, English, and Thai with English words in the same sentence. Other languages were not trained or tested.

## Results

How well OLIV hears with this model, next to other open models, how fast it is and how much memory it takes: [OLIV X1, measured](https://github.com/chayapats/oliv/blob/main/benchmark/oliv-x1.md). In short: it is the best of the nine models we tried at keeping English words in English inside Thai speech. On plain Thai it does not lead.

## Known limits

- **Distance.** It is made for one person speaking close to a microphone. Meetings recorded from across a room, and people talking over each other, come out much worse.
- **Broadcast speech.** Television and other fast, edited or noisy speech is a weak point.
- **Dialects.** We did not train for or test Northern, Northeastern (Isan) or Southern Thai. Expect more mistakes with them.
- **Names, numbers and rare terms** can be wrong, and the text may still read smoothly. The polisher can also change or drop a word that was right.
- **Silence and noise** can produce words nobody said.
- **Spelling of English words.** Whether a borrowed word is written in Thai or English letters can vary.

## Intended use

Personal dictation: messages, notes, documents, prompts and code comments, where the speaker reads the text before using it.

Do not rely on it without human review for medical, legal, safety or other important records. Do not use it to record or transcribe people without their knowledge.

## Privacy

The model runs on your own computer and needs no network once it is downloaded. The files contain no recordings. What happens to your audio and text depends on the software you run it in.

## How it was trained

**Speech.** Fine-tuned from Typhoon Whisper Turbo, with that same model as a teacher so that it kept its Thai. Training speech:

| Source | About |
|---|---|
| YODAS2 (Thai, English and mixed YouTube speech) and LibriSpeech | 145 hours |
| YODAS v3: Thai YouTube speech | 38 hours |
| Common Voice 27.0 Thai, training split | 2.5 hours |
| Synthetic speech made with VoxCPM2 | 15 hours |

Some of the Thai labels were written or checked by speech models: Typhoon Whisper Turbo, versions we tuned from it, and Lomasub Open.

**Polisher.** Fine-tuned from Gemma 4 E2B in two stages. First on about 59,000 text examples: errors that speech models made on public recordings, generated sentences, and sentences from public text collections. These examples use a list of common misspellings. Then on recordings paired with drafts, from YODAS2, YODAS v3 and synthetic speech. About 2,000 examples were written by a larger Gemma 4 model that we tuned ourselves.

**Hearing.** The audio encoder of Gemma 4 E2B, tuned on YODAS2 recordings.

**Synthetic data.** The synthetic voices were made from written descriptions, not copied from a real person. Some of the sentences they read were written by Gemma 4 26B.

## Credits

OLIV X1 stands on the work of others. Thank you to:

- **Whisper large-v3-turbo**, OpenAI (MIT)
- **[Typhoon Whisper Turbo](https://huggingface.co/typhoon-ai/typhoon-whisper-turbo)**, the Typhoon team, SCB 10X ([paper](https://arxiv.org/abs/2601.13044)). Its card gives the MIT licence and also points to the [OpenTyphoon Terms and Conditions](https://opentyphoon.ai/tac).
- **[Gemma 4](https://huggingface.co/google/gemma-4-E2B-it)**, Google DeepMind (Apache 2.0)
- **[Lomasub Open](https://huggingface.co/lomasub/lomasub-open)** (Apache 2.0) and **[VoxCPM2](https://huggingface.co/openbmb/VoxCPM2)**, OpenBMB (Apache 2.0)
- **[YODAS2](https://huggingface.co/datasets/espnet/yodas2)** and **[YODAS v3](https://huggingface.co/datasets/espnet/yodas3.1)**, Li et al., ESPnet (CC BY 4.0; the videos are CC BY 3.0 and belong to their creators)
- **[LibriSpeech](https://www.openslr.org/12)** by Vassil Panayotov, Guoguo Chen, Daniel Povey and Sanjeev Khudanpur (CC BY 4.0)
- **[Common Voice](https://commonvoice.mozilla.org)** Thai, Mozilla and its volunteers (CC0)
- **[LOTUSDIS](https://huggingface.co/datasets/nectec/LOTUSDIS)**, NECTEC, transcripts only ([paper](https://arxiv.org/abs/2509.18722), CC BY-SA 4.0)
- **[scb-mt-en-th-2020](https://huggingface.co/datasets/airesearch/scb_mt_enth_2020)**, AIResearch.in.th, VISTEC and depa ([paper](https://arxiv.org/abs/2007.03541), CC BY-SA 4.0)
- **[Gowajee Corpus](https://github.com/ekapolc/gowajee_corpus)**, Chulalongkorn University (MIT)
- **[OPUS-100](https://huggingface.co/datasets/Helsinki-NLP/opus-100)**, Zhang et al., Helsinki-NLP, about 1,300 Thai–English sentence pairs (the publisher states no licence)

[`NOTICE`](NOTICE) has the full notices.

## Licence

The model files are released under [Creative Commons Attribution-ShareAlike 4.0](LICENSE) (CC BY-SA 4.0). You may use, share and change them, also commercially, if you give credit and share your changed model under the same licence. The parts from other projects keep their own notices, listed in [`NOTICE`](NOTICE). The OLIV app's code has its own licence, MIT.

If you hold rights in any of the material above and have a concern, please open a discussion on this page.

## How to cite

```bibtex
@misc{oliv_x1_2026,
  author = {Chayapat Sriwattanachote},
  title  = {OLIV X1: on-device Thai and English dictation},
  year   = {2026},
  url    = {https://huggingface.co/chayapats/oliv-x1}
}
```

Please also cite the base models and datasets you rely on.
