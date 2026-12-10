# Licensing of oliv-openspeech

This crate is `MIT AND Apache-2.0`.

- **Apache-2.0** ([LICENSE-APACHE](LICENSE-APACHE)): Rust ports of VISAI's
  OpenSpeech inference server
  (<https://github.com/visai-ai/visai-openspeech-inference-server>, commit
  `0e972c61dd02bb498faddd049de19e304f999ffe`), Copyright VISAI AI: the
  long-audio windows in `src/window.rs` (`audio.windows`, `Windower`) and the
  prompt and greedy decoding loop in `src/lib.rs` (`ModelSpec.prompt`,
  `Engine._greedy2`, `Detokenizer`). Changed from the original: Rust, one clip
  at a time, the ONNX Runtime outputs fed back without the server's preallocated
  buffers.
- **MIT** ([LICENSE](../../../LICENSE)): everything else in this crate,
  including the SentencePiece decoder in `src/sp.rs`.

The model itself is not part of this crate: see [MODEL.md](MODEL.md).
