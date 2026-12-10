# OpenSpeech speech model

The OpenSpeech engine downloads its model on request (Settings ▸ Models); the
app does not ship it.

- Model: VISAI OpenSpeech (offline, research preview) by VISAI AI,
  <https://huggingface.co/VISAI-AI/visai-openspeech-offline-flash-preview>,
  licensed CC BY-SA 4.0. OLIV downloads its `tokenizer.model` at revision
  `60b38667eb8ba881d532c18037aa3228a5f82e85`.
- int8 export: PyThaiNLP's quantisation of that model,
  <https://huggingface.co/pythainlp/pythaiasr-visai-openspeech-offline-flash-preview-onnx>,
  licensed CC BY-SA 4.0. OLIV downloads `spec.json`, `mel_stats.json`,
  `README.md` and the graphs `encoder5`, `cross_kv3`, `dec_prefill_argmax`
  and `dec_lean_argmax` (int8) at revision
  `8eec9daaaf1073b9f5a30e51387fd4735d56579e`.
- Decoding: `oliv-openspeech` follows the decoding rules of VISAI's inference
  server (<https://github.com/visai-ai/visai-openspeech-inference-server>):
  the same 30 s windows, prompt and greedy stopping rule. One addition: a
  window whose decode runs to the token limit without ending (the model
  repeating a phrase) is decoded again in two halves that meet in a pause,
  and a piece that still does so is left out. It runs on Microsoft ONNX
  Runtime (MIT), bundled next to `oliv-sidecar`.

OLIV does not change or redistribute the model files.
