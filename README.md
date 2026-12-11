<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/hero-dark.png">
  <img src="docs/img/readme/hero-light.png" alt="OLIV: Thai and English voice typing for macOS. Typical Thai speech-to-text writes English words in Thai script; OLIV types migrate, database and PostgreSQL in English." width="100%">
</picture>

# OLIV: Thai speech-to-text and voice typing for Mac

**Hold a key, speak Thai mixed with English, and OLIV types it into any app.**<br>
On-device dictation for Apple Silicon Macs. Free, open source, no account.

[![Latest release](https://img.shields.io/github/v/release/chayapats/oliv?color=57761f&label=release)](https://github.com/chayapats/oliv/releases/latest) [![macOS 14+ on Apple Silicon](https://img.shields.io/badge/macOS%2014%2B-Apple%20Silicon-241f11?logo=apple)](#install) [![MIT license](https://img.shields.io/github/license/chayapats/oliv?color=57761f)](LICENSE) [![Downloads](https://img.shields.io/github/downloads/chayapats/oliv/total?color=57761f)](https://github.com/chayapats/oliv/releases) [![Greptile: The War on Bugs](https://www.greptile.com/badge.svg)](https://www.greptile.com/?utm_source=oss_badge&utm_medium=readme&utm_campaign=greptile_for_open_source)

<a href="https://github.com/chayapats/oliv/releases/latest/download/OLIV.dmg"><img src="https://img.shields.io/badge/Download_for_macOS-OLIV.dmg_·_27_MB-57761f?style=for-the-badge&logo=apple&logoColor=white" alt="Download OLIV for macOS (OLIV.dmg, 27 MB)" height="44"></a>

[**ภาษาไทย**](README.th.md) · [Benchmark](https://chayapats.github.io/oliv/) · [OLIV vs Wispr Flow](https://chayapats.github.io/oliv/oliv-vs-wispr.html) · [Changelog](CHANGELOG.md)

</div>

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/demo.gif">
  <img src="docs/img/readme/demo-light.gif" alt="Demo: in a Terminal running Claude Code, the user holds Right Option. OLIV's recording pill shows On-device · OpenSpeech and a waveform while they say, in Thai, that the build fails because the dependency version doesn't match. On release the pill shows Transcribing…, then OLIV pastes ตัว build fail เพราะ dependency version ไม่ตรง with build, fail, dependency and version in English. Claude Code fixes package.json. A second request, commit code แล้ว push ขึ้น repo เลย, makes Claude Code commit and push." width="100%">
</picture>

## The problem

Thai speakers who work in tech mix languages all the time: *"ตัว build fail เพราะ dependency version ไม่ตรง"*. Most Thai speech-to-text spells the English words out in Thai script:

```text
ตัวบิวท์เฟลล์เพราะดิเพนเดนซี่เวอร์ชั่นไม่ตรง
```

Then you fix every word by hand. OLIV writes those words in English, leaves your Thai alone, and pastes the result at your cursor. By default, speech recognition and cleanup run on your Mac.

## Highlights

- 🇹🇭 **Built for Thai + English.** [VISAI OpenSpeech](https://huggingface.co/VISAI-AI/visai-openspeech-offline-flash-preview), a Thai–English speech model, plus a cleanup step that restores English tech words and formats Thai. *(new in 0.2.3)*
- 🔒 **Local by default.** After a one-time model download of about 4 GB, dictation works offline and your audio stays on your Mac.
- ⚡ **Fast.** With OpenSpeech, text is ready a median 0.22 s after OLIV stops listening, which it does a fifth of a second after you let go; about 1 s when the cleanup model steps in. Measured on an M4 Pro. *(new in 0.2.3)*
- ⌨️ **Works in any app.** Slack, VS Code, Terminal with Claude Code, Notes, a browser: OLIV pastes wherever your cursor is.
- 👀 **See your words as you speak.** The pill shows what OLIV has heard while you hold the key, so you know early if it misheard. *(new in 0.2.3)*
- ✍️ **Edit by voice.** Select text and say "ทำให้สุภาพขึ้น", or speak Thai and get English. Both run on your Mac. *(new in 0.2.3)*
- 📖 **Learns your words.** Names and jargon in your Dictionary come out spelled your way. Turn on *Names on screen* and so do the names in the window you're typing into. *(new in 0.2.3)*
- 🌏 **Thai interface.** On a Mac set to Thai, OLIV's menus, Settings and notices are in Thai. *(new in 0.2.3)*
- 🆓 **Free and MIT-licensed.** No subscription, no account, no telemetry.

## What's new in 0.2.3

> **0.2.3 isn't released yet.** The download above is 0.2.2, which uses Typhoon Whisper Turbo. Everything marked *new in 0.2.3* is in this repository and arrives with the next release; until then you can [build it from source](#build-from-source).

- **OpenSpeech is the default speech engine.** [VISAI OpenSpeech](https://huggingface.co/VISAI-AI/visai-openspeech-offline-flash-preview) runs on the CPU with ONNX Runtime and downloads about 0.55 GB, against 1.5 GB for Typhoon Whisper Turbo. Text is ready a median 0.22 s after recording ends, against 1.0 s with Typhoon. OpenSpeech reads each stretch of speech a second time without punctuation and capitals, and OLIV types those plain words, which raised meaning match on our own recordings from 91% to 95%. Typhoon is still a little ahead there once OLIV's cleanup has run (97% against 95%), and it's one click away: see [How accurate is it?](#how-accurate-is-it) and the [FAQ](#faq).
- **[See your words as you speak](#see-your-words-as-you-speak).** While you hold the key, the pill shows what OLIV has heard so far, with every on-device engine. On by default; the text OLIV types still comes from the full pass after you let go, and arrives as fast as with previews off.
- **[Voice editing](#voice-editing).** *Command mode* rewrites the text you select from a spoken instruction. *Speak Thai, type English* translates your dictation. Both are off by default.
- **[Names on screen](#names-on-screen).** Optional: OLIV reads the window you're dictating into and spells the names it shows, for that one dictation. That text never leaves your Mac.
- **[Report a wrong result](#recent-dictations-and-wrong-result-reports).** Preview a report, edit it, then open it as a GitHub issue. OLIV sends nothing itself.
- **[Thai interface](#thai-interface)** on Macs set to Thai.
- **Long dictations come back whole.** A dictation longer than about 20 seconds was transcribed up to six times over and could end with nothing typed. It is now transcribed once, keeps its last words, and no longer ends in words you never said.
- **Thai numbers and repeated words read better.** "วันที่สามสิบเอ็ด" is the 31st, "สองจุดแปดล้านบาท" is 2.8 ล้านบาท, a number stands apart from the words beside it (ราคา 500 บาท), and a word you start over is no longer shortened to ๆ.
- **Cleanup leaves your Thai alone.** It no longer rewrites a misheard name into unrelated Thai words, changes a number, writes a short Thai sentence in English, skips a phrase, or puts Korean, Lao or Russian letters into your text.
- **Smaller fixes.** Volume comes back when headphones connect or drop out while you dictate. The pill shows on every desktop after an app leaves full screen. OLIV uses no CPU between dictations.

Every change is in the [changelog](CHANGELOG.md).

## How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/pipeline-dark.png">
  <img src="docs/img/readme/pipeline-light.png" alt="How OLIV works. Dictation, all on the Mac: hold a key and speak; VISAI OpenSpeech transcribes on the CPU; the Rust core fixes known words, numbers and your Dictionary; when jargon came out in Thai script, Gemma E2B writes it in English while guards keep your Thai; the text is pasted at the cursor. Voice editing, also on the Mac and off by default: Command mode takes selected text and a spoken instruction such as ทำให้สุภาพขึ้น, Gemma E2B rewrites it and guardrails check it, and it replaces the selection; Thai to English transcribes and cleans your Thai, Gemma E2B translates it, and English is pasted. Example: typical Thai speech-to-text ตัวบิวท์เฟลล์เพราะดิเพนเดนซี่เวอร์ชั่นไม่ตรง becomes ตัว build fail เพราะ dependency version ไม่ตรง." width="100%">
</picture>

1. **Speak.** Hold the push-to-talk key (Right ⌥ by default). A small pill shows that OLIV is listening, which engine it's using and the words it has heard so far. OLIV keeps listening for a fifth of a second after you let go, so your last word isn't cut off.
2. **Transcribe.** OpenSpeech runs on the CPU with [ONNX Runtime](https://github.com/microsoft/onnxruntime). Typhoon Whisper Turbo, Pathumma and Whisper large-v3 run on the GPU with [MLX](https://github.com/ml-explore/mlx).
3. **Fix known words.** A Rust core applies a built-in dictionary, sound-alike matching, number and `ๆ` formatting, and your Dictionary. With Names on screen on, names from the window you're typing into count too, ranked below your Dictionary.
4. **Restore English.** When English jargon came out in Thai script, a small on-device language model, [Gemma E2B](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit), writes it in English. Guards put back Thai the model rewrote, such as a changed number or a Thai name spelled in English. The model runs only when a transcript may need it: with OpenSpeech, on 87 of our 264 test clips. The rest skip it, which is why most dictations take a fraction of a second.
5. **Paste.** The text appears at your cursor. In apps you mark as verbatim, OLIV pastes the raw transcript.

## How accurate is it?

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/chart-dark.png">
  <img src="docs/img/readme/chart-light.png" alt="Bar chart of phrases with the right meaning on 194 everyday Thai–English clips, each speech model alone and then with OLIV's cleanup. OpenSpeech, OLIV's default: 88% then 96%. Typhoon Turbo, an OLIV option: 77% then 97%. Whisper large-v3 on the Mac: 84% then 89%. Groq-hosted Whisper large-v3: 85% then 91%. Pathumma: 60% then 86%. OpenSpeech and Typhoon measured on 11 December 2026; the other engines' 28 October transcripts run again through today's cleanup." width="100%">
</picture>

Measured on 11 December 2026 on an M4 Pro with OLIV 0.2.3, each on-device engine on the same recordings. OpenSpeech was measured last, with the current build; Typhoon was not measured again.

| Test set | OpenSpeech (default) | Typhoon Whisper Turbo | Clips |
|---|---:|---:|---:|
| Everyday speech (tuning set) | 96% (88% without cleanup) | 97% (77%) | 194 |
| **Held out** (new jargon, never used for tuning) | **95%** (88%) | **95%** (60%) | 40 |
| Confirmation | 87% (73%) | 97% (47%) | 30 |
| All | 95% (86%) | 97% (71%) | 264 |
| Median time to text once recording ends | 0.22 s | 1.0 s | 264 |

In the chart, Whisper large-v3, Groq and Pathumma are their 28 October transcripts run through today's cleanup (with 0.2.2's cleanup they scored 90%, 91% and 88%).

- **OpenSpeech hears better; Typhoon is still a little ahead after cleanup.** Before cleanup, OpenSpeech wins on every set. After cleanup, Typhoon is ahead on the everyday and confirmation sets, and the two are even on the held-out set. OLIV's cleanup is good at Typhoon's usual mistake, English jargon written in Thai script. OpenSpeech more often hears an English term as a different word or drops it, and cleanup can't restore what was never heard: running the language model on every Thai dictation, not only when needed, raised OpenSpeech by only one of the 194 everyday clips.
- **Word for word, OpenSpeech is ahead.** Word error rate over all 264 clips: OpenSpeech 13.0%, Typhoon 14.7%. The gap in meaning comes from a few English terms that change it.
- **OpenSpeech is the default for speed and size.** Its transcripts needed the language model on 87 of 264 clips (Typhoon's on 137). Its median is 0.22 s, and 0.96 s when the model ran; Typhoon's is 1.0 s, and 1.1 s when the model ran. The Mac was busier during the OpenSpeech run than during Typhoon's.
- **Cleanup still matters.** On the held-out set without cleanup: 88% with OpenSpeech, 60% with Typhoon.
- **Names on a public benchmark.** On [Thai ContextASR Bench](https://huggingface.co/datasets/wayu-ai/thai-contextasr-bench) (2,062 utterances, many voices), OLIV with OpenSpeech recognizes 63% of the names and terms on a supplied list, against 43% without the list ([method](benchmark/contextasr.md)).
- **Other voices.** On FLEURS Thai (237 recordings of 80 sentences, read by several people), 96.2% kept their meaning with Typhoon and 95.4% with OpenSpeech, after cleanup. OpenSpeech scored 97.0% here before OLIV typed its plain words; on the full FLEURS Thai test set (1,021 recordings) that change made no real difference (92.7% before, 92.6% after). The exact wording varies with the voice ([details](benchmark/speakers.md)).

**Limits.** "Meaning match" is LaBSE similarity of at least 0.80, not word-for-word accuracy. Every clip in the private sets above was recorded by one speaker, the developer, on one Mac, and OLIV's rules were first tuned on Typhoon's transcripts of the everyday set. Recordings by other people on their own Macs and in noisy rooms are still to come ([#18](https://github.com/chayapats/oliv/issues/18)). Names and numbers can be wrong even when the meaning counts as a match, so check before you send.

The [interactive benchmark](https://chayapats.github.io/oliv/) has failures, playable audio and the full method for 0.2.2.

## On the Mac

| Feature | What it does |
|---|---|
| **Push-to-talk** | A primary and an optional secondary shortcut: presets or any key you record. A separate shortcut (Control-Shift-Z by default) undoes the last paste. |
| **Speech engines** | OpenSpeech (default: Thai + English on the CPU, in less memory), Typhoon Whisper Turbo (Thai + English on the GPU), Pathumma, or Whisper large-v3 for mostly-English dictation. Each downloads in Settings with a progress bar. |
| **Text cleanup** | Restores English words, removes fillers (อืม, เอ่อ, um), and formats Thai: `สี่สิบห้า` → `45`, `สองจุดสี่จุดหนึ่ง` → `2.4.1`, `มากมาก` → `มากๆ`. Spoken commands such as "ขึ้นบรรทัดใหม่" or "new paragraph" are off by default. |
| **Dictionary** | Your names, acronyms and jargon guide recognition. Add a correction to turn what you say into exact text ("อีเมลของผม" → `me@example.com`). Thai entries also fix near-miss spellings (บางแคร์ → บางแค). Star, search, switch entries on and off, and import or export CSV. With the OLIV API it syncs to your other devices. |
| **Live preview** | [Your words in the pill while you hold the key](#see-your-words-as-you-speak). On by default, on-device engines only. |
| **Names on screen** | [Spell the names shown in the window you're dictating into](#names-on-screen). Off by default. |
| **Voice editing** | [Command mode and Speak Thai, type English](#voice-editing). Off by default. |
| **Verbatim apps** | Paste the raw transcript, without cleanup, in apps you choose. |
| **Audio** | Pick any microphone, cancel speaker echo so music doesn't turn into text, and lower other audio while you talk. Both are on by default. |
| **Recent dictations** | Your last 10 results in the menu, kept in memory only. Click one to copy it again, or [report one that came out wrong](#recent-dictations-and-wrong-result-reports). |
| **Cloud engines** | Groq or an OLIV server, both off until you add a key and select one. Keys are stored in the macOS Keychain. |
| **Updates** | Signed and notarized builds, updated through Sparkle. |

All settings live in the menu bar: click the OLIV icon, then **Settings…**.

### See your words as you speak

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/live-preview-dark.gif">
  <img src="docs/img/readme/live-preview-light.gif" alt="Live preview demo in a chat app. The user holds Right Option and speaks Thai mixed with English. OLIV's pill shows On-device · OpenSpeech and a waveform, then grows to show what it has heard so far, updated about every two thirds of a second. Words that have stopped changing are solid and the newest guess is dimmer: เดี๋ยวผม, then เดี๋ยวผม forward อีกที, grows into เดี๋ยวผม forward email นัดหมายให้ใส่ไว้ในคาเลนดาร์ด้วยนะ by the time the key comes up, with calendar still in Thai script. On release the pill shrinks to Transcribing…, and OLIV pastes the full pass, with calendar in English: เดี๋ยวผม forward email นัดหมายให้ใส่ไว้ใน calendar ด้วยนะ." width="100%">
</picture>

While you hold the key, the pill grows and shows the newest words OLIV has heard, updated about every two thirds of a second with OpenSpeech, so you know early if it misheard. Words that two previews in a row agree on turn solid; the newest guess is dimmer and can still change. A preview is a quick on-device pass over what you've said so far. English terms, your Dictionary words and numbers already look the way they'll be typed, but the cleanup model waits until you let go, so a rarer English word can still show in Thai script. When you let go, the full pass runs as before, and only its result is pasted. Previews are never pasted, saved or logged.

- On by default. Turn it off with **Settings ▸ General ▸ Show words as you speak** (it needs **Show recording indicator**).
- On-device engines only. With Groq or the OLIV API, nothing is previewed and no extra audio is sent.
- One preview at a time, starting after about half a second of speech. With OpenSpeech, which previews on the CPU, they come at most every 0.6 seconds and take at most 30% of the time you hold the key; with the GPU engines, as often as every 0.3 seconds. A slower Mac spaces them out, and if previews can't keep up, OLIV turns them off until it restarts.
- Letting go cancels the preview in progress and the full pass starts right away. The text OLIV types is the same, and arrives as fast, as with previews off. On an M4 Pro, OpenSpeech's previews used about 0.8 of a CPU core while the key was held, over nine public clips, and nothing once it's up.

The text in the GIF is what OLIV showed with OpenSpeech for public benchmark clip mx08 on an M4 Pro: each preview from when it appeared, then the final pass.

### Names on screen

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/names-on-screen-dark.png">
  <img src="docs/img/readme/names-on-screen-light.png" alt="Names on screen. A team chat where a message spells the visitor's name ณรงค์พงษ์. The user dictates that the visitor has arrived. With Names on screen off, OLIV types คุณณรงค์พงศ์มาแล้ว, a common spelling of the same-sounding name; with it on, OLIV types คุณณรงค์พงษ์มาแล้ว, spelled the way the chat shows it. Notes: read when you start dictating, used for that one dictation, never saved or sent; your Dictionary wins; off by default." width="100%">
</picture>

Optional and off by default: turn on **Settings ▸ Text cleanup ▸ Spell names that are on screen**. When you start dictating, OLIV reads the window you're typing into through Accessibility, picks out up to 50 likely names and terms, and uses them for that one dictation. A coworker's name in a chat or a customer's in an email comes out spelled the way it's shown, without adding it to your Dictionary.

- Your Dictionary always wins, and a name from the screen has to sound closer than a Dictionary word before it replaces anything.
- The text stays in memory on your Mac for that dictation. It is never saved, logged or sent, not even with Groq, which still gets only your audio.
- It skips password fields, password managers and verbatim apps, and doesn't run while secure input is on. It isn't used for Command mode, nor with the OLIV API engine, whose cleanup runs on the server. It needs Text cleanup on.
- Electron apps such as Slack's desktop app, Discord and VS Code show little of their text to Accessibility unless an app switches on their accessibility mode (`AXManualAccessibility`). OLIV doesn't, so it sees little there. Native apps such as Mail, Messages, Notes and TextEdit, and web pages in Safari, work. Chrome hasn't been tested.
- On [Thai ContextASR Bench](benchmark/contextasr.md#names-on-screen-2026-11), with each utterance's list of names shown as the window's text, OLIV with OpenSpeech recognized 58% of the listed names, against 43% with no list. With a window of only unrelated names, 1 of 2,062 utterances came out worse.

The example in the picture is from OLIV's tests: one transcript, with and without ณรงค์พงษ์ on screen.

### Recent dictations and wrong-result reports

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/report-wrong-result-dark.png">
  <img src="docs/img/readme/report-wrong-result-light.png" alt="Report a wrong result. The menu bar's Recent submenu with Report a Wrong Result open, listing two recent results. Next to it, the report preview: a notice that the report will be public, editable fields What OLIV typed (เก็บ vector ไว้ใน PyTorch แล้วต่อกับแหล่ง chain ทำ rack), Raw transcript (เก็บเวคเทอร์ไว้ในพายโคน แล้วต่อกับแหล่งเชนทำแร็ก) and What you meant to say (เก็บ vector ไว้ใน Pinecone แล้วต่อกับ LangChain ทำ RAG), then the mode (Dictation), engine, cleanup codes, app and macOS version and timing, a note that no audio is included, and Cancel and Open in Browser buttons." width="100%">
</picture>

OLIV has no telemetry, so a wrong result you don't report is one nobody hears about. Choose **Recent… ▸ Report a Wrong Result** and pick the result. A preview shows exactly what the report holds; edit it, add what you meant, then **Open in Browser** to get a prefilled GitHub issue. The example above is a real miss from the public benchmark clips, made with Typhoon in 0.2.2.

### Thai interface

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/thai-interface-dark.png">
  <img src="docs/img/readme/thai-interface-light.png" alt="OLIV in Thai on a Mac set to Thai: the Settings window on the General page (ทั่วไป) with a Thai sidebar, the menu bar menu in Thai, and recording pills labelled โหมดคำสั่ง, ไทย → อังกฤษ and ในเครื่อง · OpenSpeech." width="100%">
</picture>

On a Mac set to Thai, the menu, Settings, Setup, recording notices and error messages are in Thai, with the same words as the iPhone app. Macs set to any other language get English. Diagnostics and wrong-result reports stay in English so they read the same from every Mac.

## Voice editing

New in 0.2.3 and off by default: turn it on in **Settings ▸ Voice editing**. Both modes run on your Mac with the cleanup model, Gemma E2B: the rewrite and the translation happen on the Mac, and selected text is never uploaded. With a cloud engine selected, the cloud transcribes what you say and the edit still runs on the Mac, so the cleanup model must be downloaded.

### Command mode: edit selected text by voice

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/command-mode-dark.gif">
  <img src="docs/img/readme/command-mode-light.gif" alt="Command mode demo in a chat app. The draft ส่งไฟล์ deck มาด่วนเลย ลูกค้าจะเอาบ่ายนี้ is selected. The user holds Right Command and says ทำให้สุภาพขึ้น (make it more polite); OLIV's pill shows Command mode with a waveform, then Editing…. The selection is replaced by กรุณาส่งไฟล์ deck มาโดยด่วนนะคะ ลูกค้าต้องการภายในบ่ายนี้ค่ะ and the pill says Edited · Left Control + Left Shift + Z undoes it." width="100%">
</picture>

Select text in any app, hold the Command mode shortcut (Right ⌘ by default) and say what to change: "ทำให้สุภาพขึ้น", "สั้นลง", "สรุปเป็น bullet", "แก้คำผิด", "เขียนเป็นอีเมล", "ทางการขึ้น". OLIV replaces the selection, and the undo shortcut puts the original back.

- With nothing selected, it edits the text OLIV just pasted, in apps that let OLIV read it.
- If a guardrail rejects the edit (a term that went missing, a number that changed, lost its minus sign or appeared from nowhere, an answer instead of an edit, the wrong language), your text stays as it was.
- OLIV edits the selection you had when you let go of the key. If you switch apps or change the selection right after, your text is left alone; if you do it while OLIV is writing the edit, the edit goes to the clipboard instead.
- It never reads password fields and never runs in verbatim apps or password managers.

### Speak Thai, type English

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/thai-to-english-dark.gif">
  <img src="docs/img/readme/thai-to-english-light.gif" alt="Speak Thai, type English demo in a chat with Ken from the Tokyo team, who asks whether to use Redis or Kafka for the queue. The user holds their translation shortcut and says in Thai ผมไม่แน่ใจว่าควรใช้ Redis หรือ Kafka สำหรับ queue ตัวนี้ คุณคิดว่ายังไงครับ; the pill shows Thai → English, then Translating…. OLIV pastes: I'm not sure whether I should use Redis or Kafka for this queue. What do you think?" width="100%">
</picture>

Turn on **Secondary shortcut types English**, or add apps under **Always translate in these apps**. Speak Thai with your usual English mixed in, and OLIV pastes natural English. Names, product names and code terms stay as they are, and your Dictionary still applies. If OLIV isn't confident in a translation, it pastes what you said instead.

### How well it works

Measured on 3 November 2026 with Gemma E2B on an M4 Pro, on 77 invented public cases ([method and cases](benchmark/voice-edit.md)):

| | Command mode | Speak Thai, type English |
|---|---:|---:|
| Follows the instruction | 78% (31 of 40) | 100% (37 of 37) |
| Terms, names and numbers kept (applied edits) | 100% | 96% |
| Tricky cases handled (questions, "ignore previous instructions", empty or too-long input) | 8 of 8 | 5 of 5 |
| Median time for the edit, typical text, quiet machine | 0.9 s | 0.6 s |

Add the time to transcribe what you say. "Shorter" often trims only a little, and nothing checks Thai names yet: one translation dropped a name. The text in both demos above is the recorded output for benchmark cases c01 and t16.

## iPhone app and keyboard

[`ios/`](ios/README.md) is a native iPhone client for an OLIV server: speak Thai and English, get the same cleanup, and use the text where you're writing.

- **Start with one press.** Put **Toggle OLIV** on the Action button or in Control Center. OLIV records, finishes after a 1.5-second pause by default, and shows a Live Activity you can stop from the Lock Screen or Dynamic Island.
- **OLIV keyboard (optional).** An English/Thai keyboard that inserts the new result into the field you were typing in, if that field hasn't changed. Or keep Apple's keyboard and paste.
- **Dictionary sync.** The same Dictionary as your Mac and other devices, through your OLIV server.
- **Your own server.** Setup connects the app to an OLIV server with its address and an API key.
- **Report a wrong result** from any result or from History, with the same preview-first flow as the Mac.

**Status: TestFlight beta.** It needs iOS 18 or later and an API key from an OLIV server. See [ios/README.md](ios/README.md).

## Ways to run OLIV

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/ways-to-run-dark.png">
  <img src="docs/img/readme/ways-to-run-light.png" alt="Three ways to run OLIV. One, on your Mac (default): OpenSpeech, the Rust core and Gemma run on the Mac, no internet needed, audio goes nowhere, about 4 GB download once, 96% meaning match, needs an Apple Silicon Mac. Two, your own OLIV server: Mac, Linux, Windows and iPhone send audio to your GPU server, no model download on clients, Dictionary synced across devices, needs Linux with an NVIDIA GPU. Three, Groq for speech-to-text: audio goes to Groq, optional Gemma cleanup on the Mac, about 3.3 GB download or none, 91% meaning match with cleanup and 85% without, needs a Groq API key." width="100%">
</picture>

| | Your audio goes to | Model download on the Mac | Meaning match |
|---|---|---|---:|
| **On your Mac** (default) | Nowhere | About 4 GB, once | 96% with OpenSpeech, 97% with Typhoon |
| **Your own OLIV server** | Your server | None | – |
| **Groq** | Groq | About 3.3 GB for cleanup, or none | 91% with cleanup, 85% without |

Meaning match is on the 194 everyday clips, with today's cleanup. The OLIV server runs Typhoon Whisper Turbo and Gemma, converted for NVIDIA GPUs; its accuracy isn't published here.

### On your Mac (default)

Nothing to set up: OpenSpeech is selected and **Settings ▸ Dictation engine** says **Audio stays on this Mac.** Keep **Text cleanup** on for the full accuracy. To use Typhoon Whisper Turbo instead, choose it on the same page; it downloads about 1.5 GB more.

### Your own OLIV server

For developers and teams. Run speech-to-text and cleanup on a Linux machine with an NVIDIA GPU, then point your Mac, Linux, Windows and iPhone clients at it. Set up the server with [server/README.md](server/README.md) and create a key for each device with `oliv-keys`. Then, on the Mac:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/setup-server-dark.png">
  <img src="docs/img/readme/setup-server-light.png" alt="OLIV Settings, Cloud services and Dictation engine pages: 1, turn on Enable OLIV API; 2, Server URL https://oliv.example.com; 3, Individual API key; 4, Check connection; 5, choose OLIV API under Cloud engines." width="100%">
</picture>

1. In **Cloud services**, turn on **Enable OLIV API**.
2. Enter your **Server URL**, the base URL only (for example `https://oliv.example.com`).
3. Paste this device's **Individual API key**. It's stored in the macOS Keychain.
4. Click **Check connection**.
5. In **Dictation engine**, choose **OLIV API**.

The Mac downloads no speech models in this mode (voice editing still needs the cleanup model). Your Dictionary syncs across the devices whose keys you link with `oliv-keys profile link` ([server/docs/DICTIONARY.md](server/docs/DICTIONARY.md)). On Linux and Windows, use the [desktop client](desktop/README.md).

### Groq for speech-to-text

Groq runs Whisper large-v3 in the cloud. OLIV can still clean up the text on your Mac.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/readme/setup-groq-dark.png">
  <img src="docs/img/readme/setup-groq-light.png" alt="OLIV Settings: 1, turn on Enable Groq in Cloud services; 2, paste the Groq API key; 3, choose Groq under Cloud engines in Dictation engine; 4, the Enable text cleanup switch in Text cleanup, 91% when on and 85% when off." width="100%">
</picture>

1. Create an API key at [console.groq.com](https://console.groq.com/keys). In **Cloud services**, turn on **Enable Groq**.
2. Paste the key. It's stored in the macOS Keychain.
3. In **Dictation engine**, choose **Groq**.
4. In **Text cleanup**, choose how much OLIV does after Groq:
   - **On (91%):** Gemma runs on your Mac (about 3.3 GB download), restores English words, formats Thai numbers and applies your whole Dictionary.
   - **Off (85%):** no model to download. Only Dictionary entries with a correction are applied; plain Dictionary words are sent to Groq as recognition hints.

If Groq fails, OLIV retries once on OpenSpeech, but only if that model is downloaded.

## Install

1. **[Download OLIV.dmg](https://github.com/chayapats/oliv/releases/latest/download/OLIV.dmg)** (about 27 MB, signed and notarized by Apple).
2. Open it and drag **OLIV** into **Applications**.
3. Launch OLIV and allow **Microphone** and **Accessibility**. Accessibility lets OLIV paste into other apps.
4. Setup downloads the models from Hugging Face, about **4 GB** once.
   - Speech: [`pythainlp/pythaiasr-visai-openspeech-offline-flash-preview-onnx`](https://huggingface.co/pythainlp/pythaiasr-visai-openspeech-offline-flash-preview-onnx) with the tokenizer of [`VISAI-AI/visai-openspeech-offline-flash-preview`](https://huggingface.co/VISAI-AI/visai-openspeech-offline-flash-preview), about 0.55 GB (PyThaiNLP's int8 export of VISAI OpenSpeech)
   - Cleanup: [`mlx-community/gemma-4-e2b-it-4bit`](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit), about 3.3 GB
5. Hold **Right ⌥ Option**, speak, and let go.

**Requirements:** an Apple Silicon Mac (M1 or newer) with macOS 14 Sonoma or later.

## Privacy

What leaves your Mac depends on the engine you choose:

| Mode | What leaves your Mac | Where it goes |
|---|---|---|
| **On-device engines** (default) | No audio and no text | – |
| **OLIV API** | Your recordings and your Dictionary | Your server, and whatever terminates TLS in front of it |
| **Groq** | Your recordings and your Dictionary words, as recognition hints | Groq |
| **Voice editing** | Nothing: selected text is edited and translated on the Mac | – |
| **Live preview** | Nothing: previews run only with on-device engines | – |
| **Names on screen** (opt-in) | Nothing: the window's text is read on the Mac for one dictation, then dropped | – |

- Cloud engines are off until you add a key and select one.
- The OLIV server keeps audio and text in memory only. Its usage log records key, route, status and timings ([server privacy](server/README.md#data-and-privacy)).
- Recent dictations are kept in memory and cleared when you quit.
- **Report a Wrong Result** opens a preview you can edit, then a prefilled **public** GitHub issue in your browser. It holds what OLIV typed, the raw transcript, what you meant (if you add it), the engine, the cleanup steps, the app and macOS version, and timing. A report about a Command mode edit or a translation also holds the text you selected (or the Thai that was translated) and what you asked for. It never includes audio, your server address, API keys or your Dictionary. OLIV sends nothing itself: the issue exists only if you submit it.
- **Copy Diagnostics** creates a plain-text support report without transcripts or API keys.
- No analytics and no telemetry. The network is used for the model download, update checks, and any cloud engine you choose.

## Linux and Windows

The [OLIV desktop client](desktop/README.md) runs on Linux (Hyprland/Wayland) and Windows 10/11. Hold Right Shift, speak, let go. It has no models of its own: it needs an [OLIV server](server/README.md) you run on a GPU machine, or a key from someone who runs one.

## FAQ

<details>
<summary><b>Is OLIV a free alternative to Wispr Flow or Superwhisper for Thai?</b></summary>

Yes. It's free, open source and focused on Thai mixed with English. On our 264-clip Thai–English set, [Wispr Flow](https://chayapats.github.io/oliv/oliv-vs-wispr.html) kept the meaning of 93% of clips (28 October 2026). OLIV 0.2.3 keeps 95% with its default engine, OpenSpeech, and 97% with Typhoon Whisper Turbo (11 December 2026, same recordings). Wispr is ahead on dense jargon: 100% of the heavy-mix clips, against 92% with OpenSpeech and 98% with Typhoon. OLIV is ahead on spoken numbers and line breaks, partly a matter of style. OLIV is quicker: with OpenSpeech, a median 0.22 s after it stops listening, which it does a fifth of a second after you let go; Wispr took 1.4 s from release. Wispr runs in the cloud; OLIV runs on your Mac. One speaker, each tested once.
</details>

<details>
<summary><b>OpenSpeech or Typhoon: which engine should I use?</b></summary>

Both run on your Mac; switch in **Settings ▸ Dictation engine**.

- **OpenSpeech** (default) is the quick, light one: a median 0.22 s to text, about 0.55 GB to download, and it runs on the CPU, leaving the GPU free. It hears speech better before cleanup (86% against 71% on our 264 clips) and gets more words right (word error rate 13.0% against 14.7%).
- **Typhoon Whisper Turbo** is a little more accurate on our own recordings once cleanup has run: 97% against 95%; on the held-out set both score 95%. It also did a little better on other people's voices (FLEURS Thai: 96.2% against 95.4%). It's strongest when you pack Thai sentences with English tech terms. It takes a median 1.0 s, downloads about 1.5 GB and runs on the GPU.

Our recordings come from one speaker, and OLIV's rules were first tuned on Typhoon, so try both with your own voice.
</details>

<details>
<summary><b>Does it work offline?</b></summary>

Yes. After the one-time model download, dictation and voice editing need no internet connection.
</details>

<details>
<summary><b>Can I dictate only English, or only Thai?</b></summary>

Yes. OpenSpeech and Typhoon Whisper Turbo handle Thai, English and mixed speech. For mostly-English dictation, switch to Whisper large-v3 in Settings.
</details>

<details>
<summary><b>Why does OLIV need Accessibility permission?</b></summary>

To paste into the app you're using. In Command mode it also reads the text you selected, only while you use the Command mode shortcut, and never from a password field. If you turn on Names on screen, it reads the window you're dictating into when you start, never a password field or a password manager.
</details>

<details>
<summary><b>Does it work on Intel Macs?</b></summary>

No. OLIV is built for Apple Silicon only: the cleanup model and the GPU engines run on Apple's MLX.
</details>

## Build from source

Requires an Apple Silicon Mac with macOS 14+, Xcode, [Rust](https://rustup.rs) and XcodeGen. Python is not needed.

```bash
brew install xcodegen ripgrep
xcodebuild -downloadComponent MetalToolchain
bash scripts/build_app.sh   # → build/OLIV.app
bash scripts/test.sh        # Rust, native runtime and Swift tests
```

| Path | What it is |
|---|---|
| `macos/` | The Mac app: Swift UI and on-device MLX inference |
| `rust/` | Shared crates: `oliv-text-core`, the text pipeline the Mac app and the server share, and `oliv-openspeech`, the OpenSpeech engine the Mac app runs |
| `server/` | Self-hostable OLIV server for your own GPU machine ([server/README.md](server/README.md)) |
| `desktop/` | Linux and Windows client for an OLIV server ([desktop/README.md](desktop/README.md)) |
| `ios/` | iPhone app and OLIV keyboard, in TestFlight beta ([ios/README.md](ios/README.md)) |
| `benchmark/` | Evaluation tools and published results ([benchmark/README.md](benchmark/README.md)) |

## Contributing

Issues and pull requests are welcome, in Thai or English. Please read [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately as described in [SECURITY.md](SECURITY.md). To measure OLIV on your own recordings, see [benchmark/README.md](benchmark/README.md).

If OLIV saves you time, a ⭐ helps other Thai speakers find it.

## Credits and license

- **Code:** [MIT](LICENSE) © 2026 Chayapat Sriwattanachote.
- **Speech model (default):** [VISAI OpenSpeech](https://huggingface.co/VISAI-AI/visai-openspeech-offline-flash-preview) by VISAI AI with [PyThaiNLP's int8 export](https://huggingface.co/pythainlp/pythaiasr-visai-openspeech-offline-flash-preview-onnx), both CC BY-SA 4.0. OLIV downloads them unchanged and runs them with [ONNX Runtime](https://github.com/microsoft/onnxruntime) (MIT); see [`rust/crates/oliv-openspeech`](rust/crates/oliv-openspeech/MODEL.md).
- **Typhoon (optional engine):** Typhoon Whisper Turbo by [SCB 10X](https://huggingface.co/typhoon-ai/typhoon-whisper-turbo) (MIT), based on OpenAI Whisper. OLIV ships [an MLX conversion](https://huggingface.co/chayapats/typhoon-whisper-turbo-mlx); credit for the model goes to the original authors.
- **Cleanup model:** Gemma, under its own upstream license.
- **Libraries:** [MLX Swift](https://github.com/ml-explore/mlx-swift), [ONNX Runtime](https://github.com/microsoft/onnxruntime), [Sparkle](https://sparkle-project.org) and the Rust crates in `rust/Cargo.lock`. Their licenses ship inside the app.

Third-party names such as Groq, Whisper and Wispr Flow belong to their owners. Comparisons use our own Thai–English dictation set and were run once.
