# Where the model helper comes from

`oliv-inference` runs OLIV X1 on Apple Silicon: a speech model writes down what
it hears, a language model tidies it, and an audio encoder lets that language
model hear the recording too.

The helper makes no network connection: the app downloads and checks the
models. (MLX has code for computing on several computers together, which the
helper does not use.) It reads the folders named in its environment, and only
when a request needs a model:

| Variable | What it names |
|---|---|
| `OLIV_WHISPER_MODEL_DIRECTORY` | the speech model: `config.json` and safetensors |
| `OLIV_CLEANUP_MODEL_DIRECTORY` | the language model, a Gemma 4, with its `tokenizer.json` |
| `OLIV_HEARING_FILE` | the audio encoder of that model; without it the model only reads |
| `OLIV_WHISPER_TOKENIZER` | the folder `whisper-tokenizer`, if it is not beside the helper |

It speaks JSON over stdin and stdout, a line per message. It contains no model
weights and no recordings.

## Linked libraries

- [MLX Swift](https://github.com/ml-explore/mlx-swift) 0.32.3 (MIT), with MLX,
  MLX C, metal-cpp, fmt and JSON for Modern C++ inside, and
  [Swift Numerics](https://github.com/apple/swift-numerics) (Apache-2.0).
- [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm), commit
  `3615fe461c7c8c5ff90c40c70ca30e8b46399727` (MIT): the code of the Gemma 4 model.
- [Hugging Face tokenizers](https://github.com/huggingface/tokenizers) 0.22.2
  (Apache-2.0), a Rust library, linked statically through a small C interface.
  In the app, `rust/INDEX.md` lists it with the crates it needs.

## Adapted code

- **Speech model** (`Whisper/`): config, attention, weight names, tokenizer and mel
  features are adapted from
  [mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift), commit
  `dbe5eaac964e8257785f9d015c81f819a38016a8` (MIT; LICENSE-mlx-audio-swift).
  The rules for timestamps and for moving through a recording, the precise
  attention and the mel filterbanks follow mlx-whisper 0.4.3 (MIT;
  LICENSE-mlx-whisper). The two filterbank files are little-endian Float32,
  80 and 128 bands by 201 frequencies.
- **Audio encoder** (`GemmaAudio.swift`): Gemma 4's encoder and its mel features,
  after [mlx-vlm](https://github.com/Neywa-Labs/mlx-vlm) 0.8.5 (MIT;
  LICENSE-mlx-vlm). MLX Swift LM leaves these weights out. The linear layers
  are quantised to 8 bits as they load.
- **Tokenizer files** (`whisper-tokenizer/`): from openai/whisper-large-v3 at
  `06f233fe06e710322aca913c1bc4249a0d71fce1` (Apache-2.0; LICENSE beside them).

## OLIV's own

- `GemmaLoader.swift` leaves the per-layer embedding table, a large part of the
  model, in the mapped file and copies out the rows it needs on the CPU. The
  folder must stay readable, and its files unchanged, while the helper runs.
- `GemmaTokenizer.swift` writes the one form of the chat template OLIV uses:
  one message of the user, without thinking.
- `ModelRuntime.answer` is greedy, scores only the last place of the prompt, and
  keeps MLX to a fixed amount of memory beyond the models (`Memory.memoryLimit`).
- `GuessedWriting.swift` is prompt-lookup decoding with the draft as the guess,
  over a cache that can take tokens back, and the start of the prompt read once.
  The answers are those of greedy decoding a token at a time, but for exact ties
  between two scores: those fall by the kernel MLX picks for the number of
  tokens read together.
- `SecondThoughts.swift` scores each place where the answer differs from the
  draft, after listening, against the draft's words.
- A speech model whose `config.json` has `shortest_window` (seconds, OLIV's own
  key) was trained on windows shorter than 30 s. For a short recording its
  encoder reads the recording plus one second, at least that long, and the full
  window only for a retry. `OLIV_WHISPER_FULL_WINDOW=1` turns that off.
