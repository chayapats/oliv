# Test recordings

`fleurs-th-15912532957086827000.wav` is one public recording of read Thai
(7.68 seconds, a sentence with numbers and an English name), used to check
that on-device dictation gives the same text on every platform.

- Source: FLEURS, Thai (`th_th`), test split, recording `15912532957086827000`
  — Conneau et al., "FLEURS: Few-shot Learning Evaluation of Universal
  Representations of Speech", 2022. <https://huggingface.co/datasets/google/fleurs>
- Licence: Creative Commons Attribution 4.0 (CC BY 4.0),
  <https://creativecommons.org/licenses/by/4.0/>. This file keeps that
  licence; OLIV's MIT licence does not apply to it.
- Change made: converted from 32-bit float to 16-bit PCM (still mono, 16 kHz),
  the format the client records in.

Beside it:

- `fleurs-th-15912532957086827000.raw.txt`: what VISAI OpenSpeech int8 hears
  in it (the same text OLIV's Mac app gets for this file).
- `fleurs-th-15912532957086827000.txt`: what `oliv transcribe` prints for it
  with the default `[dictate]` options (numbers written as digits).

The speaker says "Dunlap broadside"; the model writes "Dunlap Broad Site".
The files record what the model gives, not what was said.
