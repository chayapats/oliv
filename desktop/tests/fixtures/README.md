# Test recordings

Two public recordings of read Thai, used to check that on-device dictation
gives the same text on every platform:

- `fleurs-th-15912532957086827000.wav` (7.68 seconds): a sentence with numbers
  and an English name. The text rules finish it on their own.
- `fleurs-th-11242970885386071809.wav` (6.72 seconds): a sentence with a
  foreign name that the speech model writes in Thai letters. The text
  pipeline would hand this one to a cleanup language model; the tests use it
  to check both ways, with and without one.

About both:

- Source: FLEURS, Thai (`th_th`), test split, recordings
  `15912532957086827000` and `11242970885386071809` — Conneau et al., "FLEURS:
  Few-shot Learning Evaluation of Universal Representations of Speech", 2022.
  <https://huggingface.co/datasets/google/fleurs>
- Licence: Creative Commons Attribution 4.0 (CC BY 4.0),
  <https://creativecommons.org/licenses/by/4.0/>. These files keep that
  licence; OLIV's MIT licence does not apply to them.
- Change made: converted from 32-bit float to 16-bit PCM (still mono, 16 kHz),
  the format the client records in.

Beside each:

- `<name>.raw.txt`: what VISAI OpenSpeech int8 hears in it, decoded for
  dictation (plain words, as OLIV's Mac app types them).
- `<name>.txt`: what `oliv transcribe` prints for it with the default
  `[dictate]` options and no cleanup model (numbers written as digits, Thai
  written without spaces).

In the first, the speaker says "Dunlap broadside" and the model writes
"dunlab brotsite" (it wrote "Dunlap Broad Site" before dictation used the
plain decode). In the second, Northern Mariana comes out as "นอทเทิร์นมาเรียน่า"
unless a cleanup model writes it in English. The files record what the model
gives, not what was said.

The second recording replaced `3850102446793561623` (Gibson), whose name the
plain decode writes as "กิ๊บสัน", a spelling the text pipeline takes for Thai, so
that sentence no longer asks for a cleanup model.
