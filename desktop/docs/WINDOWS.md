# OLIV on Windows

The Windows client is a native port of the Linux client: hold **Right Shift** to
record, release to dictate and paste, **Escape** while holding to cancel. Speech
becomes text in one of two places, chosen in `config.toml`:

- **On this PC** (the default for a new install): the VISAI OpenSpeech speech model
  runs on the processor through Microsoft's ONNX Runtime, then OLIV's text rules tidy
  the result. No server, no account, no GPU. Audio never leaves the PC.
- **On your own OLIV server** (`oliv-api`): the client only records, uploads and
  pastes. Vocabulary, replacements, pending/history and retry behave the same.

Target: Windows 10/11 on x64 PCs and Windows 11 on ARM64 PCs (Snapdragon and
other Windows on Arm), with the Windows default microphone.

## Install (dictation on this PC)

1. Download and extract the complete release ZIP (from the `desktop` workflow
   artifacts, see [CI](#ci-and-artifacts)) into a folder, and check its SHA-256.
   Take `oliv-windows-x64-…` for most PCs and `oliv-windows-arm64-…` for a Windows
   on Arm PC (Settings → System → About → System type says "ARM-based processor").
   The x64 package also runs on an ARM64 PC, through Windows' emulation, more
   slowly: in a Windows 11 ARM64 VM on a busy Mac a 20-second dictation took
   1.7-2.0 s to turn into text with the x64 package and 0.7-1.1 s with the ARM64
   one (a comparison, not a PC's speed).
2. In a normal (non-admin) PowerShell in that folder, run:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\install-client.ps1
   ```

   It installs `oliv.exe` and `onnxruntime.dll`, downloads the speech model (about
   545 MB, once; an interrupted download continues when you run it again) and starts
   OLIV. `-SkipModel` leaves the model to `oliv.exe models download`.
3. Choose the default microphone in Windows Settings and allow desktop apps to use
   the microphone. Hold Right Shift, speak, let go.

Check it at any time:

```powershell
& "$env:LOCALAPPDATA\Programs\Oliv\oliv.exe" models        # model files, and whether ONNX Runtime loads
& "$env:LOCALAPPDATA\Programs\Oliv\oliv.exe" status --json
```

What to expect:

- The first press after a start (or after 15 idle minutes) loads the model. That
  begins when the key goes down; if it is still loading when you let go, the pill
  shows กำลังโหลดโมเดล… and then กำลังแปลง….
- With the model loaded, `oliv.exe` uses about 600 MB of memory and about 650 MB at
  the peak of a dictation; idle it uses under 10 MB before the first dictation and
  under 70 MB after the model is unloaded. After `unload_after_minutes` without a
  dictation (15 by default; `[local]` in the config) the model is unloaded. A
  7.7-second sentence takes about 0.6 s to turn into text, after about 1.6 s to load
  the model, on GitHub's x64 Windows Server runners (2 processor cores), and 0.4 s
  after 1.2 s on its Windows 11 on Arm runner (4 cores of an Azure Cobalt 100); the
  CI log prints them for every run. Nobody has measured a desktop or laptop PC yet.
- If the model is not downloaded, pressing the key shows a notice naming the
  command instead of recording.
- Local mode has no cleanup language model unless you run one, so English words
  inside Thai sentences are written in Thai letters more often than with a server
  or the Mac app (figures, and how to add a language model with llama.cpp, in the
  [README](../README.md#on-this-computer-or-a-server)). Put the words you use in
  `[dictate] vocabulary`.
- The exact text can differ slightly between kinds of processor, because the model's
  arithmetic takes a different path on each. On an x64 processor without AVX2 (older
  or low-end PCs, such as some Celeron, Pentium and Atom laptops) 30 of 237 public
  FLEURS recordings came out with some different text (half of them only in spaces
  or capitals), at the same accuracy (8.40% of characters wrong, against 8.39% with
  AVX2). That was measured under emulation on a Mac; nobody has measured how much
  slower such a processor is.

### Dictating for longer than 8 seconds (Filter Keys)

Holding Right Shift for 8 seconds is also the Windows keyboard shortcut for Filter
Keys, and it is on by default. Windows then asks "Do you want to turn on Filter
Keys?". That prompt takes the keyboard: OLIV no longer sees Right Shift being let
go, and the text would be pasted into the prompt. Windows makes that decision when
the key goes down, so the shortcut has to be off before you start speaking.

- **The installer asks once:** "Turn the Filter Keys shortcut off while OLIV
  runs?". Yes writes `[windows] pause_filter_keys_shortcut = true` to
  `config.toml`. Then the daemon turns off that shortcut, and only that, each time
  it starts. Filter Keys itself is not changed. Nothing is written to your Windows
  profile, so the saved setting comes back when you sign out. No, or no answer
  within 60 seconds, changes nothing. The question is not asked when the shortcut
  is already off, or when the installer has no person to ask (CI, scripts). Answer
  in advance with `-PauseFilterKeysShortcut` or `-KeepFilterKeysShortcut`.
- **To undo it,** run the installer with `-KeepFilterKeysShortcut`: it sets the key
  to `false` and puts the shortcut back at once. Uninstalling also puts it back,
  and so does signing out once the key is `false`. Turning the shortcut on in
  Settings > Accessibility > Keyboard > Filter keys also works right away.
- **With the shortcut left on,** a dictation held past 8 seconds ends at the
  prompt. While Right Shift is held, Windows repeats it about 30 times a second.
  When those repeats stop and no release follows within 1 second (or three repeat
  gaps, for slow repeat settings), OLIV stops the recording. A notice says why.
  The text from the first 9 seconds or so goes wherever the focus is, which is the
  prompt, so take it from `oliv.exe last`. Answer the prompt with No.
- Every recording ends after 2 minutes at the latest, and then it is sent.
- `oliv.exe status --json` shows `"filter_keys_shortcut": "on"` or `"off"`.

Measured in a Windows 11 ARM64 VM with a USB keyboard (QEMU):
- With the shortcut on, the prompt took the focus 8.2-8.6 s after the key went down.
  After that, the keyboard hook saw no further repeats and no release, at all.
  Neither `GetAsyncKeyState` nor Raw Input showed the key down while the hook
  swallowed it, so they cannot tell when it is let go.
- Turning the shortcut off after the key went down still gave the prompt.
- With the shortcut turned off before the press, a 20-second hold repeated 590
  times and ended with a normal release. The saved setting (`Flags` = 126) was
  unchanged.

Not checked: a physical keyboard on a real PC, and Windows 10.

### If ONNX Runtime does not load

`onnxruntime.dll` is Microsoft's official build and needs the Microsoft Visual C++
runtime (`VCRUNTIME140.dll`, `VCRUNTIME140_1.dll`, `MSVCP140.dll`, `MSVCP140_1.dll`).
Most PCs have it because other programs installed it; a new Windows installation may
not. (`oliv.exe` itself needs no such runtime.)

When ONNX Runtime does not load and those files are not in the Windows system
folder, the installer downloads Microsoft's installer for the runtime from
<https://aka.ms/vs/17/release/vc_redist.x64.exe> (`vc_redist.arm64.exe` for the
ARM64 package), runs it only if Windows confirms that Microsoft signed the file,
and tells you that Windows may ask for permission: that one step installs for the
whole PC and needs an administrator. OLIV does not
ship or copy those files itself. If you decline, have no administrator rights, or
passed `-NoVCRuntime`, the installer and `oliv.exe models` say that ONNX Runtime
does not load; install Microsoft's package yourself and run the installer again.
`-InstallVCRuntime` runs Microsoft's installer even when the files seem to be there.

### Usage data from ONNX Runtime

Microsoft's ONNX Runtime can report usage to Microsoft. On Windows it does that
through Windows' event tracing: left alone, each time it starts it writes a
`ProcessInfo` event (ONNX Runtime version, processor model, number of processors,
memory size; marked as Windows diagnostic data, which Windows passes on as the PC's
diagnostic data setting allows) and two that mark its start-up, before the
library's own off switch can be called. The only thing that stops this is the
variable `ORT_RUNNING_UNIT_TESTS=1`, a signal ONNX Runtime's own test harness uses
(in 1.32.0 only its telemetry code reads it): with it the library does not register
its event-tracing provider at all. `oliv.exe` sets it, and `ORT_DISABLE_TELEMETRY=1`
(the switch Microsoft's macOS and Linux builds read), for itself before the library
starts, calls the library's off switch too, and refuses to load the library
otherwise.

CI checks this on every run on GitHub's Windows runners: a dictation by `oliv.exe`
writes no event to ONNX Runtime's provider (`Microsoft.ML.ONNXRuntime`), while the
library started without OLIV's switches does; and neither leaves a usage store on
disk (no `Microsoft\DeveloperTools\.onnxruntime` under `%LOCALAPPDATA%`,
`%APPDATA%`, `%USERPROFILE%`, `%ProgramData%` or `%TEMP%`).

### Licences of what is downloaded

- Speech model: VISAI OpenSpeech (offline, research preview) by VISAI AI,
  <https://huggingface.co/VISAI-AI/visai-openspeech-offline-flash-preview>, in
  PyThaiNLP's int8 export,
  <https://huggingface.co/pythainlp/pythaiasr-visai-openspeech-offline-flash-preview-onnx>.
  Both CC BY-SA 4.0. OLIV downloads the files from those repositories at pinned
  revisions, checks each against its SHA-256, and neither changes nor
  redistributes them; the model cards are kept beside the files.
- ONNX Runtime 1.32.0 by Microsoft, MIT. `ONNXRUNTIME-LICENSE.txt` and
  `ONNXRUNTIME-ThirdPartyNotices.txt` are installed beside `onnxruntime.dll`. The
  installer accepts only the file whose SHA-256 matches Microsoft's release, and
  `oliv.exe` loads it by its full path (Windows has an older `onnxruntime.dll` of its
  own in `System32`, which is never used).

## Install (with your own server)

1. Install as above with `-ServerOnly`, which leaves out ONNX Runtime and the
   speech model.
2. Open the config with `notepad "$env:APPDATA\oliv\config.toml"`, set
   `[engine] mode = "server"`, and fill in `[server]`: `url` is your OLIV server's
   HTTPS base URL (for example `https://oliv.example.com`, without `/v1/dictate`),
   `token` your individual key, and optionally `timeout_seconds` (10–180, default
   120). Do not put the key on a command line or in a commit.
3. HTTPS certificates are always verified; never disable TLS verification. Plain HTTP
   is only accepted for loopback/private-network servers.
4. `& "$env:LOCALAPPDATA\Programs\Oliv\oliv.exe" health` checks that the server
   answers. The daemon reads the config again for every dictation, so no restart is
   needed.

A config written for an earlier version (a filled-in `[server]` and no `[engine]`)
keeps using the server.

## What the installer does

The installer installs for the current user only, needs no admin rights, does not
change PATH and does not touch the server. It asks one question, about Windows'
Filter Keys shortcut ([above](#dictating-for-longer-than-8-seconds-filter-keys)). Re-installing keeps the existing
config/key/history/model and stops only the process whose executable path matches
the file being updated.

Sign-in startup is registered under
`HKCU\Software\Microsoft\Windows\CurrentVersion\Run\OlivWindows`, which runs Windows
PowerShell and the daemon with hidden windows (no VBScript).

| Data | Location |
|---|---|
| Program, launcher, `onnxruntime.dll` | `%LOCALAPPDATA%\Programs\Oliv` |
| Config and key | `%APPDATA%\oliv\config.toml` |
| History, pending recordings, API cooldown | `%LOCALAPPDATA%\oliv` |
| Speech model | `%LOCALAPPDATA%\oliv\models` |
| Launcher logs | `%LOCALAPPDATA%\oliv\daemon.stdout.log`, `daemon.stderr.log` |

The installer restricts the config and data folders (and the config file itself) to
the current user and SYSTEM. Pending recordings can contain private speech: never
upload the data folder to GitHub or a CI artifact.

Developer options:

```powershell
# Build from source (Rust MSVC + Visual Studio C++ Build Tools)
$env:RUSTFLAGS = '-C target-feature=+crt-static'
cargo build --locked --release --target x86_64-pc-windows-msvc --manifest-path desktop/Cargo.toml
powershell -NoProfile -ExecutionPolicy Bypass -File .\desktop\deploy\install-client.ps1 -BinaryPath .\desktop\target\x86_64-pc-windows-msvc\release\oliv.exe -NoStart -NoAutoStart

# History / turn kept recordings into text
& "$env:LOCALAPPDATA\Programs\Oliv\oliv.exe" history 10
& "$env:LOCALAPPDATA\Programs\Oliv\oliv.exe" retry

# A 16 kHz WAV file to text through the local engine (prints only; --json adds timings)
& "$env:LOCALAPPDATA\Programs\Oliv\oliv.exe" transcribe .\recording.wav

# Debug: run the daemon in this window (stop the running one first)
& "$env:LOCALAPPDATA\Programs\Oliv\oliv.exe" daemon
```

`-NoStart` skips starting now, `-NoAutoStart` leaves the startup registry unchanged,
`-InstallDir` installs elsewhere. If an OLIV startup entry points at another
installation, uninstall that one before moving.

Installing from a source checkout, the installer has no `onnxruntime.dll` next to
it: it downloads Microsoft's release ZIP (about 97 MB) from
`github.com/microsoft/onnxruntime`, checks the ZIP and the DLL against their pinned
SHA-256 and installs only the DLL and its licence files. `-OnnxRuntimePath` names a
DLL you already have (it must be that same build); `-ServerOnly` skips it.

## Uninstall

```powershell
# Keeps config/key/history/pending and the downloaded model
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Programs\Oliv\uninstall-client.ps1"

# Or explicitly delete all private data and the model as well
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Programs\Oliv\uninstall-client.ps1" -RemoveUserData
```

The uninstaller removes only the startup entry that matches this installation, stops
only the same executable path and deletes only files the installer created. If you
had let OLIV turn off the Filter Keys shortcut, the uninstaller turns it back on as
your Windows setting says. When
running it from a source checkout for a custom location, pass the same `-InstallDir`.

## CI and artifacts

[`.github/workflows/desktop.yml`](../../.github/workflows/desktop.yml) runs on GitHub's
`windows-2022` and `windows-2025` runners (and a Linux job). With isolated temporary
config/data, synthetic silence, two public recordings and a loopback HTTP server
(never a production API, real key or anyone's own recording) it runs `cargo fmt`,
`cargo clippy`, `cargo test`, a release build, and:

- dictation on the runner itself: the installer, run as a user runs it, fetches
  Microsoft's ONNX Runtime and the speech model (both cached between runs, both
  checked against pinned SHA-256) and runs Microsoft's Visual C++ runtime
  installer; the public recordings in
  [`tests/fixtures`](../tests/fixtures/README.md) must come out as the expected text
  through the library, `oliv transcribe` and `oliv retry`, from program, model and
  recording folders with Thai names; a stand-in for the optional cleanup model
  must be asked for the one sentence that wants it, and only for that one; the
  installed daemon must load the model when the key command arrives and unload it
  after the idle time. The log prints the load and decoding times and the memory
  used on that runner;
- ONNX Runtime's usage data: a dictation by `oliv.exe` must leave no usage store in
  the runner's profile and write no event to the library's event-tracing provider,
  while the library started without OLIV's switches (a comparison test) must be
  seen writing events, so the check is known to work;

- the real executable against mock HTTP: options/bearer key/WAV contract, history,
  configured timeout, errors, cooldown, retry and concurrent retry;
- `SendInput` through the real paste path into a native EDIT control (Thai, English,
  emoji, multi-line) and restoring clipboards holding text, bitmaps and file lists;
- a real keyboard hook: injected Right Shift does not start recording, the overlay
  does not take focus, a new user copy is not overwritten;
- WASAPI enumeration and the no-microphone case, resampling of synthetic data, named
  pipe timeouts/malformed input/multiple clients, and pipe/file ACLs;
- the PowerShell 5.1 installer/uninstaller: repeated launch, upgrade while running,
  damaged config, startup registry, Thai/space/apostrophe paths, and preservation of
  config/history/user files.

The native desktop tests are `#[ignore]`d in normal runs (they inject input and use
the clipboard) and are run explicitly in the `Native desktop and daemon regression
tests` step. On the Windows on Arm runner Windows refuses the foreground to the
paste test's window, so that one test is skipped there (paste into Notepad with the
ARM64 build was checked in a Windows 11 ARM64 VM instead). The builds target
`x86_64-pc-windows-msvc` and `aarch64-pc-windows-msvc` with `crt-static`, so the C
runtime is linked into `oliv.exe`.

A successful run uploads `oliv-windows-x64-windows-2022` and
`oliv-windows-x64-windows-2025` (same x64 MSVC target, different runner image) and
`oliv-windows-arm64-windows-11-arm` (the `aarch64-pc-windows-msvc` target, built and
tested on GitHub's Windows 11 on Arm runner with Microsoft's ARM64 ONNX Runtime). Each
holds a ZIP and its SHA-256 with `oliv.exe`, Microsoft's `onnxruntime.dll` with its
licence and notices, the example config, installer, uninstaller, this guide and
`BUILD.txt` (commit, toolchain, OS, ONNX Runtime build). The speech model is never in
the package. Only distribute an artifact from a run where every job and the final
test-outcome gate passed.

Runners are Windows Server images (and Windows 11 for the ARM64 job) with an
Administrator token, Visual Studio (so the Visual C++ runtime is always there) and
no microphone. A compile check from Linux
(`cargo clippy --target x86_64-pc-windows-gnu`) or CI does not prove microphone,
physical keys, overlay, paste into real apps, autostart, a PC without the Visual C++
runtime, or dictation speed on a user's Windows 10/11 desktop. That needs the
acceptance list below.

## Desktop acceptance

On Windows 10/11 with a normal user account; record the Windows version, audio
device, target app/version, commit and the result of each item:

- [ ] Local mode, new install with the plain install command: hold and release Right Shift once, Thai/English pasted correctly, nothing sent anywhere.
- [ ] Filter Keys: answer yes during install, then hold Right Shift for 20 s and for 60 s while speaking. No Filter Keys prompt appears, and the whole text is pasted into Notepad. With the shortcut on, a 10 s hold ends at the prompt, the notice says why, and `status` is `idle`.
- [ ] Local mode: seconds from key release to paste for a short and a long sentence (first press after start, and with the model loaded); memory of `oliv.exe` loaded and after the idle unload; processor model.
- [ ] Local mode on a PC that never had the Visual C++ runtime installed: the installer offers Microsoft's installer, Windows asks for permission, and `oliv.exe models` then says that ONNX Runtime loads; with the permission declined it says what is missing.
- [ ] Server mode: hold and release Right Shift once: one clip, one request, Thai/English pasted correctly.
- [ ] Escape while recording: cancelled, no request, no paste; Left Shift still types capitals.
- [ ] No microphone / permission off / device unplugged mid-recording: an error, and the next recording works.
- [ ] Switching default input, USB/Bluetooth, 44.1/48 kHz devices: audio is not distorted.
- [ ] Overlay shows recording/processing/notice, never steals focus or blocks clicks, and appears on the right monitor with mixed DPI.
- [ ] Paste into Notepad, a browser, VS Code and a terminal, and the previous clipboard is restored.
- [ ] Previous clipboard holding text/image/files, and switching windows while waiting for the API.
- [ ] Network down or API error (server mode), or the model folder renamed (local mode): a pending file, `retry` handles it exactly once, history is correct.
- [ ] Sign out/in and reboot: the daemon starts hidden once, Right Shift works once the network is up.
- [ ] Reinstall/uninstall: key and data preserved, OLIV processes from other checkouts untouched.
- [ ] Latency from key release to paste, idle CPU/RSS, memory while recording (measured on Windows, not borrowed from Linux).

Windows restricts input across integrity levels: an app running as Administrator may
not accept a paste from OLIV running as a normal user. Test with apps at the same
level first; see Microsoft's [SendInput / UIPI](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-sendinput) notes.
