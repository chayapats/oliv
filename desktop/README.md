<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../docs/img/readme/desktop-hero-dark.png">
  <img src="../docs/img/readme/desktop-hero-light.png" alt="OLIV desktop, the Linux and Windows client: hold Right Shift, speak Thai and English, let go. A Windows Notepad window and a Hyprland terminal both show mixed Thai and English text, above the blue recording pill." width="100%">
</picture>

# OLIV desktop client (Linux and Windows)

**Hold Right Shift, speak Thai mixed with English, let go.**<br>
The cleaned text is pasted into the focused app on Linux (Hyprland/Wayland) and Windows 10/11.

[![Desktop CI](https://github.com/chayapats/oliv/actions/workflows/desktop.yml/badge.svg)](https://github.com/chayapats/oliv/actions/workflows/desktop.yml) [![Rust](https://img.shields.io/badge/client-Rust-241f11?logo=rust)](src) [![Linux: Hyprland](https://img.shields.io/badge/Linux-Hyprland%20%2F%20Wayland-57761f?logo=linux&logoColor=white)](#install-on-linux) [![Windows 10/11](https://img.shields.io/badge/Windows-10%20%2F%2011-57761f)](#install-on-windows) [![MIT license](https://img.shields.io/github/license/chayapats/oliv?color=57761f)](../LICENSE)

[Install on Windows](#install-on-windows) · [Install on Linux](#install-on-linux) · [On this computer or a server](#on-this-computer-or-a-server) · [Run your own server](../server/README.md) · [Mac app](../README.md)

</div>

<br>

<p align="center">
  <img src="../docs/img/readme/desktop-demo.gif" alt="Demo on Hyprland: in a terminal running Claude Code, the user holds Right Shift and the blue waveform pill appears at the bottom of the screen. On release the pill shows กำลังแปลง… (converting), then the prompt ช่วยเขียน unit test ให้ function parse_config หน่อย แล้วรัน cargo test ด้วย is pasted with the English words spelled in English." width="100%">
</p>

This is a small native Rust client. It records audio, turns it into text and pastes
the text. Speech becomes text in one of two places, chosen in `config.toml`:

- **On this computer** (the default): the
  [VISAI OpenSpeech](https://huggingface.co/VISAI-AI/visai-openspeech-offline-flash-preview)
  speech model runs on the CPU, then OLIV's text rules tidy the result. No server,
  no account, no GPU; audio never leaves the computer. One model download of about
  545 MB, which the Windows installer does for you.
- **On your own OLIV server** (`oliv-api`, see [`../server/`](../server/)): the client
  only records, uploads and pastes; the server also runs a cleanup language model.

The macOS app in [`../macos/`](../macos/) is separate.

## Highlights

- ⌨️ **Push-to-talk anywhere.** Hold Right Shift to record, release to dictate. Left Shift keeps working normally.
- 💬 **Shows what it's doing.** A small pill at the bottom of the screen shows a live waveform while you speak, กำลังโหลดโมเดล… while the model loads and กำลังแปลง… while the text is made.
- 🏠 **Works with no server.** The speech model runs on your own CPU; nothing is uploaded.
- 🔒 **Strict about where audio goes.** With a server: HTTPS with certificate checks, plain HTTP only on loopback and private networks, and redirects are always refused. In local mode nothing is sent at all.
- 🔁 **Never loses a recording.** A failed dictation keeps the WAV in `pending/`; `oliv retry` turns it into text later.
- 🧩 **Your words, your format.** Vocabulary, ordered replacements, filler removal and Thai number formatting in `config.toml`.

## Platforms

| | Linux | Windows |
|---|---|---|
| Desktop | Wayland + wlr layer-shell, Hyprland | Windows 10/11 x64, Windows 11 ARM64 |
| Audio | PipeWire | WASAPI default input (via CPAL) |
| Hotkey | Hyprland binds calling `oliv start/stop/cancel` | Low-level keyboard hook (physical Right Shift) |
| Paste | `wl-copy` + `hyprctl` (Ctrl+V, Shift+Insert in terminals) | Unicode clipboard + `SendInput` (Ctrl+V, Shift+Insert in consoles) |
| Daemon IPC | Unix socket `$XDG_RUNTIME_DIR/oliv.sock` | Named pipe `\\.\pipe\oliv-<user SID>` (user/SYSTEM only) |
| Autostart | systemd user unit `oliv.service` | `HKCU\...\Run\OlivWindows` (hidden PowerShell launcher) |
| On-device speech | OpenSpeech int8 on the CPU, ONNX Runtime 1.32.0 (x64, arm64) | the same (x64 and arm64, both built and tested in CI) |

## On this computer or a server

```toml
[engine]
mode = "local"    # or "server"
```

Without `[engine]`, a filled-in `[server]` means the server (so an existing config
keeps working) and anything else means this computer: no config file, no
`[server]`, or the example's untouched placeholder key.

| | On this computer (`local`) | Your OLIV server (`server`) |
|---|---|---|
| Audio goes to | nowhere | your server |
| Speech model | VISAI OpenSpeech int8 on the CPU | the server's (GPU) |
| Text clean-up | OLIV's rules: dictionary of tech words, your vocabulary by sound, fillers, replacements, Thai numbers. A language model too if you run one ([below](#optional-a-language-model-for-clean-up)) | the same rules plus a cleanup language model |
| Download | about 545 MB once, plus ONNX Runtime (20 MB, in the Windows package) | none |
| Memory | about 650 MB while the model is loaded; it is unloaded after 15 idle minutes | a few MB |
| Speed | a 7.7-second sentence in about 0.6 s, after about 1.6 s to load the model at the first press | the server's |
| Needs | a 64-bit processor; no GPU | a server and a key |

Memory and speed are from GitHub's x64 Windows Server runners, which have 2
processor cores (4 threads); its Windows 11 on Arm runner (4 cores) takes 0.4 s
after 1.2 s. Nobody has measured a desktop or laptop PC yet.

**What the rules alone cost.** Measured on a Mac with the same speech engine and
this client's text pipeline, as the share of recordings whose text keeps its
meaning: on our 264 everyday Thai–English clips, 87.9% with the rules alone, 92.4%
with the optional language model below, and 86.0% with no clean-up at all (the Mac
app gets 94.7%: it has its own language model, and spoken formatting commands that
this client does not have). On 237 public FLEURS recordings of read Thai it is
97.0% with the rules alone or no clean-up, and 96.6% with the language model.
The language model mostly turns English words written in Thai letters back into
English, so expect more of those without it; add the words you use to
`vocabulary`. None of this was measured on Windows or Linux PCs: there the
engine gives the expected text for our two test recordings, and nothing more is
claimed.

As in the Mac app, a dictation decodes each recording twice from one run of the
model's encoder, once with punctuation and capitals and once as plain words, and
types the plain words with the first decode's pauses and acronyms. On our 264 clips
that keeps the meaning of 232 instead of 223 with the rules alone. It costs
decoding time: for the 7.7-second test sentence on the same 2-core GitHub runner
processor, 0.6 s instead of 0.43 s; over 79 public FLEURS clips of 5 to 35 seconds,
18% more (measured with the Windows build under emulation on a Mac, so as a ratio
only).

The model is VISAI OpenSpeech (offline, research preview) by VISAI AI in
PyThaiNLP's int8 export, both CC BY-SA 4.0. The client downloads the files from
their Hugging Face repositories at pinned revisions, checks each against its
SHA-256, and neither changes nor redistributes them.

```text
oliv models             what is downloaded, and whether ONNX Runtime loads
oliv models download    fetch the model (continues an interrupted download)
oliv models verify      read every file again against its checksum
oliv transcribe a.wav   a 16 kHz WAV file to text, through the whole local pipeline
```

### Optional: a language model for clean-up

When a sentence seems to have English words written in Thai letters (about one in
three of our everyday clips, one in four of FLEURS), the text pipeline can hand it
to a language model. In local mode that is a
[llama.cpp](https://github.com/ggml-org/llama.cpp) server on the same computer,
which you download and start yourself; OLIV's own server runs the same model the
same way.

1. From llama.cpp's releases take the build for your system (for a Windows PC
   without a suitable GPU: `llama-<version>-bin-win-cpu-x64.zip`, about 19 MB), and
   from <https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF> take
   `gemma-4-E2B-it-Q4_K_M.gguf` (Gemma 4 E2B by Google, 3.1 GB, Apache 2.0).
2. Start it and leave it running:

   ```text
   llama-server -m gemma-4-E2B-it-Q4_K_M.gguf -c 2048 -np 1 -fa on -ctk q8_0 -ctv q8_0 --reasoning off --swa-full --port 8080
   ```

   Keep `--swa-full`: with it the fixed instructions (about 370 tokens) are read
   once, and each sentence after that costs only its own words. Without it they
   are read again for every sentence, which is most of the time spent.
3. Tell OLIV where it is:

   ```toml
   [local]
   cleanup_url = "http://127.0.0.1:8080"
   ```

`oliv models` then says whether the model answers. What it costs, measured on an
Apple M4 Pro with llama.cpp held to 4 processor threads and no GPU: about 1.2
seconds more for a sentence that goes to the model (nine in ten under 3.6 s; the
first after a start 3 to 7 s), 1.7 GB of memory for llama.cpp, 3.1 GB on disk.
On one of GitHub's Windows runners (2 cores of an AMD EPYC server processor),
llama.cpp's Windows build took 7.2 s for the first sentence after a start and
1.3 s when the same sentence came again; it used 2.7 GB of memory there (1.4 GB
of its own, the rest the model file read from disk). A new sentence also has its
own words to read (about 65 tokens a second there), so expect roughly 2 to 4
seconds a sentence on a processor like that: an estimate, not a measurement.

The address must be on this computer (`127.0.0.1`, `[::1]` or `localhost`):
anything else is refused when the config is read, no proxy is used, and only the
text is sent, never audio. If the model is not running, takes longer than
`cleanup_timeout_seconds` (15), or answers with something the pipeline's guards
reject, the rules' text is used.

**Usage data.** Microsoft's ONNX Runtime can report usage to Microsoft: on macOS
and Linux it keeps a store for that in the home folder, on Windows it writes
start-up events (its version, the processor model, the memory size) to Windows'
event tracing. `oliv` switches both off before the library starts and refuses to
load it otherwise; CI checks on every run that a dictation leaves no store and
writes no such event. Details in
[docs/WINDOWS.md](docs/WINDOWS.md#usage-data-from-onnx-runtime).

## Server and key

Only for `mode = "server"`. You need:

- The base URL of an OLIV server, e.g. `https://oliv.example.com`. Do not add `/v1/dictate`.
- An individual API key with scope `dictate` for this person/device, from the server operator.

The client sends audio only to that URL, over HTTPS with certificate and hostname
verification (rustls + WebPKI roots). Plain `http://` is accepted only for loopback,
RFC1918 LAN and CGNAT (`100.64.0.0/10`) addresses, for self-hosting on a private
network. Redirects are always rejected, so a key or recording never follows a `Location`.

## Install on Linux

The Linux desktop client has been used with a server. Dictation on this computer
runs the same engine, and CI runs it on Linux x64 against a test recording, but
nobody has yet used local mode on a Linux desktop day to day.

Requires Rust/Cargo, a C toolchain with clang/libclang and pkg-config, PipeWire/SPA,
Wayland and xkbcommon development libraries, Hyprland, `wl-clipboard`, `notify-send`
and the Noto Sans / Noto Sans Thai fonts.

- Arch: `base-devel clang pkgconf pipewire libpipewire wayland libxkbcommon wl-clipboard libnotify noto-fonts noto-fonts-extra`
- Debian/Ubuntu (build deps): `build-essential pkg-config libclang-dev libpipewire-0.3-dev libwayland-dev libxkbcommon-dev`

Create a **new** private config (this never overwrites an existing one):

```sh
install -d -m 700 "${XDG_CONFIG_HOME:-$HOME/.config}/oliv"
(umask 077; set -C; cat desktop/config.example.toml > "${XDG_CONFIG_HOME:-$HOME/.config}/oliv/config.toml")
```

The example dictates on this computer. For a server, edit it with your editor
(never paste the key into a shell command or commit it):

```toml
[engine]
mode = "server"

[server]
url = "https://oliv.example.com"   # your OLIV server
token = "PUT-YOUR-INDIVIDUAL-KEY-HERE"
timeout_seconds = 120
```

A server that offers a [free trial](../server/README.md#free-trial) gives you both
lines on its `/try` page, with no account.

Then install and check:

```sh
chmod 600 "${XDG_CONFIG_HOME:-$HOME/.config}/oliv/config.toml"
desktop/deploy/install-client.sh
# Only for dictation on this computer: Microsoft's ONNX Runtime and the model.
desktop/deploy/fetch-onnxruntime.sh ~/.local/lib/oliv
oliv models download
oliv health
oliv status
```

`fetch-onnxruntime.sh` downloads Microsoft's ONNX Runtime 1.32.0 release for this
processor, checks it against its pinned SHA-256 and puts `libonnxruntime.so` in the
folder you name. `~/.local/lib/oliv` is where `~/.local/bin/oliv` looks for it.

`install-client.sh` builds the client, installs `~/.local/bin/oliv`, enables and
restarts the `oliv.service` user unit, and adds the Right Shift (record) and
Shift+Esc (cancel) binds to `~/.config/hypr/bindings.lua` once, after backing it up.
It never touches your config, history or saved recordings. If you have no
`bindings.lua`, add the equivalent binds yourself:

```lua
hl.bind('Shift_R', hl.dsp.exec_cmd('~/.local/bin/oliv start'))
hl.bind('SHIFT + Shift_R', hl.dsp.exec_cmd('~/.local/bin/oliv stop'), { release = true })
hl.bind('SHIFT + Escape', hl.dsp.exec_cmd('~/.local/bin/oliv cancel'))
```

Logs: `journalctl --user -u oliv.service -n 50 --no-pager`.

## Install on Windows

Get `oliv.exe` either from a `desktop` CI artifact (ZIP with `oliv.exe`,
`onnxruntime.dll` and its licence, example config, installer, uninstaller,
`WINDOWS.md` and `BUILD.txt`; check its SHA-256) or by building it (Rust MSVC
toolchain + Visual Studio C++ Build Tools):

```powershell
$env:RUSTFLAGS = '-C target-feature=+crt-static'
cargo build --locked --release --target x86_64-pc-windows-msvc --manifest-path desktop/Cargo.toml
```

Install for the current user (no PATH change). The installer also downloads the
speech model (about 545 MB, once) and starts OLIV:

```powershell
# From an extracted ZIP:
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-client.ps1
# From a source checkout (downloads Microsoft's ONNX Runtime, about 97 MB, once):
powershell -NoProfile -ExecutionPolicy Bypass -File .\desktop\deploy\install-client.ps1
```

That is all for dictation on this computer. Hold Right Shift to record, release to
dictate, press Escape while holding to cancel. Left Shift keeps working normally.
OLIV starts hidden at the next sign-in. Allow desktop apps to use the microphone in
Windows privacy settings.

No administrator rights are needed, with one exception: Microsoft's ONNX Runtime
needs Microsoft's Visual C++ runtime, which most PCs already have. On a PC without
it the installer downloads Microsoft's own installer for it, checks that Microsoft
signed the file, and Windows then asks for permission to run it
([details](docs/WINDOWS.md#if-onnx-runtime-does-not-load)).

Holding Right Shift for 8 seconds is also Windows' shortcut for Filter Keys, and its
prompt ends a longer dictation. The installer asks whether OLIV may turn that
shortcut (only the shortcut) off while it runs, until you sign out
([details](docs/WINDOWS.md#dictating-for-longer-than-8-seconds-filter-keys)).

An interrupted model download continues when you run the installer again. With
`-SkipModel` the installer leaves the model for later:

```powershell
& "$env:LOCALAPPDATA\Programs\Oliv\oliv.exe" models download
& "$env:LOCALAPPDATA\Programs\Oliv\oliv.exe" models
```

To use a server instead, edit the config; the daemon reads it again for every
dictation, so no restart is needed:

```powershell
notepad "$env:APPDATA\oliv\config.toml"   # [engine] mode = "server", then [server] url and token
& "$env:LOCALAPPDATA\Programs\Oliv\oliv.exe" health
```

Installer switches: `-SkipModel`, `-ServerOnly` (no ONNX Runtime and no model: a
client that only talks to a server), `-NoVCRuntime` (never run Microsoft's Visual
C++ installer, only say when it is needed), `-InstallVCRuntime` (run it even if the
runtime seems to be there), `-OnnxRuntimePath <onnxruntime.dll>`, `-NoStart`,
`-NoAutoStart` (leave the startup entry unchanged), `-InstallDir <path>`,
`-BinaryPath <oliv.exe>`. Re-installing keeps config, key, history, pending
recordings and the model, and stops only the process whose executable path matches
this installation. Uninstall (keeps user data and the model unless `-RemoveUserData`):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Programs\Oliv\uninstall-client.ps1"
```

More detail, including the desktop acceptance checklist: [docs/WINDOWS.md](docs/WINDOWS.md).

## Files

| Data | Linux | Windows |
|---|---|---|
| Config + key | `${XDG_CONFIG_HOME:-~/.config}/oliv/config.toml` (must be mode 600) | `%APPDATA%\oliv\config.toml` (user/SYSTEM-only ACL) |
| History, pending WAVs, cooldown | `${XDG_STATE_HOME:-~/.local/state}/oliv/` | `%LOCALAPPDATA%\oliv\` |
| Daemon logs | user journal | `%LOCALAPPDATA%\oliv\daemon.stdout.log`, `daemon.stderr.log` |
| Speech model (local mode) | `${XDG_DATA_HOME:-~/.local/share}/oliv/models/` | `%LOCALAPPDATA%\oliv\models\` |
| ONNX Runtime (local mode) | `libonnxruntime.so` beside `oliv` or in `../lib/oliv/` | `onnxruntime.dll` beside `oliv.exe` |

The daemon re-reads the config for every dictation, so engine, key or vocabulary
edits apply immediately. See [config.example.toml](config.example.toml) for
`[engine]`, `[local]` (`threads`, `unload_after_minutes`, `cleanup_url`,
`cleanup_timeout_seconds`), `[dictate]` (`cleanup`,
`remove_fillers`, `thai_format`, `vocabulary`) and ordered `[replacements]`.
`OLIV_MODELS_DIR` moves the model folder; `HF_ENDPOINT` names a Hugging Face mirror
(every file is still checked against its pinned SHA-256).
Pending recordings are your real voice: never upload the state directory with a bug report.

## Use

```text
oliv status [--json]        daemon state, engine, model state and pending count
oliv health                 local: the model is there and ONNX Runtime loads;
                            server: unauthenticated liveness (not models or key)
oliv last                   print the last dictated text
oliv retry                  turn recordings kept in pending/ into text, print it
oliv history [N] [--json]   recent dictations
oliv models [status|download|verify] [--json]
                            the on-device speech model
oliv transcribe <file.wav> [--json]
                            a 16 kHz WAV file to text on this computer
oliv start | stop | cancel  control a recording (Linux binds use these)
oliv daemon                 run the daemon in the foreground (stop the installed one first)
```

- In local mode the model starts loading when the key goes down and stays in memory
  until 15 minutes pass without a dictation (`[local] unload_after_minutes`). If the
  model is not downloaded, the key press says so instead of recording.
- A failed dictation (network, timeout, non-200, malformed reply; in local mode a
  model that will not load) keeps the WAV in `pending/` and shows a notice. Nothing
  is retried automatically.
- `oliv retry` takes pending files oldest first, one at a time, stops at the first
  failure, prints text and records history without pasting. If exactly one text was
  recovered it is copied to the clipboard.
- `429` (and `5xx` with `Retry-After`) starts a cooldown that honours `Retry-After`
  (seconds or HTTP date, default 60 s). It is stored in the state directory and shared
  by the daemon and the CLI across restarts; new recordings during it go to `pending/`.
- Every request identifies itself as `oliv-linux/<version>` or `oliv-windows/<version>`.

Error messages and troubleshooting: [docs/API-MIGRATION.md](docs/API-MIGRATION.md).

## Develop

```sh
cd desktop
cargo fmt --all -- --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked --all-targets
```

On Windows also run the native desktop tests in a disposable session (they inject
keys and use the clipboard): `cargo test --locked native_ -- --ignored --test-threads=1`.
CI: [`.github/workflows/desktop.yml`](../.github/workflows/desktop.yml). Code map, locks
and the test matrix: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).
