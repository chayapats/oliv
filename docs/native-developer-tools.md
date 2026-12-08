# Native developer tooling

The app runtime migration initially retained the previous prototype and
interpreter-based developer tools. This follow-up removes those dependencies
from maintained source, tests, benchmarks and release packaging.

- Rust `oliv-test-worker` replaces both the fake JSON sidecar and the real
  HTTP/TLS fixtures used by XCTest. TLS certificates are generated in memory;
  no system trust changes or credentials are needed.
- Rust `oliv-dev` evaluates the shipped workers, scores Thai WER/CER and keyword
  recall, produces local HTML reports and drives native semantic scoring.
  `oliv-dev long` decodes long recordings several times and dictates them
  through the sidecar: the text must be the same every time, end with the
  reference's closing words, miss no stretch of the reference and come back
  at all. `oliv-dev flow-score` scores
  a cleanup that rewrites a dictation against the text the speaker meant:
  close to it, with the same numbers and no added word. `oliv-dev smart`
  dictates each recording of a manifest without and with Smart mode, the
  second time from the first run's transcript, and writes both texts, why
  Smart mode kept or refused its answer, and the time it added; a manifest
  line with `raw` replays that transcript instead of recognising the
  recording again. Its output is what `flow-score --outputs` reads.
  Smart mode takes out of a cleaned dictation what the speaker took back
  while talking: a corrected value, a phrase started twice, a filler phrase.
  It may only delete whole words of the cleaned text and falls back to that
  text otherwise. It is off and has no Settings control until it is measured
  on recordings it was not tuned on; `defaults write com.oliv.app
  oliv.smartMode -bool true` turns it on for a trial.
- Swift `oliv-semantic` uses MLX BERT with cached LaBSE safetensors and Rust
  WordPiece tokenization. It is kept outside the application bundle.
- Swift `oliv-dmg` writes Finder layout metadata with pinned MIT-licensed
  DSStore and renders installer assets with AppKit. `build_dmg.sh` uses hdiutil
  to create, mount, style, verify and compress the installer without Finder
  automation. Release signing, notarization and Sparkle remain unchanged.
- Swift `oliv-apple-dictation` (`tools/apple-dictation`, macOS 26+ at run time)
  feeds clips to Apple's on-device `DictationTranscriber` for the
  [comparison benchmark](../benchmark/dictation-transcriber.md). It is a
  developer tool only; the app does not use it.
- Swift `oliv-ane-whisper` (`tools/ane-whisper`) runs converted Typhoon models
  through Core ML/WhisperKit, either as a manifest CLI or a benchmark inference
  helper behind the production Rust sidecar. Swift `oliv-apple-cleanup`
  (`tools/apple-cleanup`) tests the on-device Foundation Models language model.
  The [results and reproduction notes](../benchmark/ane-foundation-models.md)
  cover accuracy, memory accounting and full-pipeline latency. These helpers
  stay outside the app; Apple variant diagnostics require the macOS 27 SDK.
- Frozen public golden fixtures remain independent reference outputs. They
  are not regenerated from the Rust code being tested.

The old CLI app, reference pipeline, research spikes and third-party Wispr
automation are retired, not rewritten into new supported features. They were
retired before the 0.2.0 public release. System Python installations and other
projects are outside this migration's scope.

Build tools with `bash scripts/build_dev.sh`, run model-free tests with
`bash scripts/test.sh`, and create an installer with
`bash scripts/build_dmg.sh build/OLIV.app dist/OLIV-local.dmg 'OLIV local'`.
For benchmark details see [../benchmark/README.md](../benchmark/README.md).

Tests do not need downloaded models. To keep model-state UI tests from scanning
an existing model cache, use a separate
empty cache for the test runner:

```sh
mkdir -p build/test-models
HF_HOME="$PWD/build/test-models" TEST_RUNNER_HF_HOME="$PWD/build/test-models" \
  bash scripts/test.sh
```

The cache override applies only to that command and its test processes.

## Verification on 2026-10-09

- 259 XCTest cases passed with native Rust socket/IPC fixtures, with no skipped
  interpreter-dependent tests; 65 Rust test functions passed, including the
  unchanged 109,436 public golden records and new metric/CLI regression tests.
- Rustfmt, Clippy with warnings denied, shell syntax and the native source
  tripwire passed. No maintained interpreter sources or requirement files remain.
- Three local recordings exercised filler, formatting and vocabulary evaluation;
  JSON rescoring preserved metrics and text. Local HTML reporting passed.
- Native LaBSE matched 30 saved reference pairs across three configurations:
  maximum absolute cosine difference 0.000048, mean 0.000020. This is a sampled
  check, not a full rebaseline of the published benchmark matrix.
- The styled DMG was built, its Finder metadata read back, and its image checksum
  verified. The app bundle remains separately signed with the existing Developer ID.

Audio and reference pairs used for local validation remain private and untracked.
No microphone capture, paste, external publishing or password entry was needed.
