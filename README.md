<div align="center">

**English** | [ไทย](README.th.md)

<picture><source media="(prefers-reduced-motion: reduce)" srcset="docs/img/mascot/wave.webp"><img src="docs/img/mascot/wave-moving.webp" alt="OLIV, a small green olive, waves hello" width="170"></picture>

# Hi, I'm OLIV. You talk, I type.

**Voice typing for Mac, for people who mix Thai and English.**

Hold a key, talk, let go. Your words appear in the app you're using.<br>
It's free, and your voice stays on your Mac.

<a href="https://github.com/chayapats/oliv/releases/latest/download/OLIV.dmg"><img src="docs/img/download-en.png" alt="Download OLIV for Mac" height="56"></a>

<sub>For a Mac with an M1 chip or newer, macOS 14 or later, and about 5 GB of free space</sub>

</div>

<a href="https://chayapats.github.io/oliv/#watch"><picture><source media="(prefers-reduced-motion: reduce)" srcset="docs/img/hero-en.png"><img src="docs/img/demo-en.webp" alt="OLIV holds down the Option key and says a sentence that mixes Thai and English. When it lets go, เดี๋ยว forward email ให้ แล้วใส่ไว้ใน calendar ด้วยนะ is typed, the Thai in Thai and forward, email and calendar in English." width="100%"></picture></a>

<p align="center"><a href="https://chayapats.github.io/oliv/#watch"><b>Watch it with sound</b></a> (20 seconds)</p>

## Start in three steps

1. **[Download OLIV](https://github.com/chayapats/oliv/releases/latest/download/OLIV.dmg)**, open the file, and drag OLIV into Applications.
2. **Open OLIV.** Allow the three things it asks for, then press **Download (4.0 GB)**. That gets OLIV X1, the part that understands you. You download it once, and if your internet drops, it picks up where it left off.
3. **Say hello.** Hold the **right ⌥ Option** key, talk, and let go when you're done.

That's all! OLIV now works in your other apps too, even without internet. Click where you want the text, hold the key, and talk.

> **Prefer Thai?** Click **ไทย** above the olive when OLIV first opens, or later at the bottom left of its window. OLIV opens again in Thai.

<img src="docs/img/first-run-en.png" alt="The three steps in OLIV's window the first time it opens: allow the permissions, download OLIV X1, say your first sentence." width="100%">

<details>
<summary><b>Why does it ask for three permissions?</b></summary>

- **Microphone:** to hear you while you hold the key.
- **Accessibility** (macOS 27 calls it Device Control and Data Access)**:** to type into the app you're using. If you switch on **Spell names that are on screen**, also to read those names.
- **Input Monitoring:** to notice that you're holding the key, whichever app you're in.

</details>

## Good to know

**Talk the way you normally do.** Thai comes out in Thai and English comes out in English. You don't switch languages first.

**Don't worry about "um".** OLIV leaves out อืม and เอ่อ, and writes numbers as digits: say สี่สิบห้า and you get 45.

**Changed your mind?** Press **Control + Shift + Z**, with the keys on the left, right after to take the text back out.

**Lost a text?** Click the little microphone in the menu bar at the top of your screen and choose **Open OLIV**. Your last 10 texts are on the Home page, ready to copy.

**How well does it hear?** Of the nine models we tried, OLIV is the best at keeping English words in English when you mix them into Thai. On the Thai itself, some others are as good or better. [See all the numbers](benchmark/oliv-x1.md)

<img src="docs/img/mascot/love.webp" alt="" width="104" align="right">

## Teach it your words

The names of your colleagues, your clients, your projects: OLIV can't guess how they're spelled. Type each one once in **My words**, and OLIV listens for it from then on.

Spotted a wrong word in a recent text? Press **Fix a word** next to it on the Home page, and OLIV remembers it for next time.

<p align="center"><img src="docs/img/words-en.png" alt="The My words page: one box to add a word, and the list of words added so far." width="520"></p>

## Two more tricks

Both start switched off. Turn on what you like in **Voice commands**.

| | How | You say | You get |
|---|---|---|---|
| **Speak Thai, type English** | Switch it on, hold the second key it shows you, and speak Thai | ขอโทษที่ตอบช้านะ เมื่อวานติดประชุมทั้งวัน | Sorry for the late reply; I was in meetings all day yesterday. |
| **New lines by voice** | Say "ขึ้นบรรทัดใหม่" or "new line" in the middle of a sentence | ซื้อนม ขึ้นบรรทัดใหม่ ซื้อไข่ | ซื้อนม<br>ซื้อไข่ |

Read a translated text before you send it. If it isn't what you wanted, Control + Shift + Z takes it back out.

<img src="docs/img/mascot/sleep.webp" alt="" width="104" align="right">

## Your voice stays on your Mac

- OLIV sleeps until you hold the key. It listens while you hold it, and a moment longer so your last word isn't cut off.
- It turns your voice into text on your Mac. Neither the sound nor the text is sent anywhere.
- Your latest texts are kept until you quit OLIV. Then they're gone.
- There's no account, no ads and no tracking.
- OLIV goes online for two things: to download OLIV X1 once, and to check for updates.

The one exception is your own choice: [if you connect OLIV to a server](#use-an-oliv-server), your recordings go to that server.

<img src="docs/img/mascot/oops.webp" alt="" width="104" align="right">

## Oh no, something isn't right?

Most things are quick to fix.

| What happens | What to do |
|---|---|
| Nothing is typed | Open OLIV. The Home page says what's missing, usually one of the three permissions. |
| OLIV says no voice was heard | Move closer to the microphone and say it again. Still nothing? Choose another microphone in **Settings**. |
| OLIV says it couldn't paste | Your text is already copied. Press **⌘V**. |
| The download stopped | It goes on by itself when the internet is back. If it doesn't, press the button on the Home page. It picks up where it left off. |
| There isn't enough space | Make some room, then try again. If an older OLIV left files behind, OLIV offers to remove them for you. |
| OLIV's window is in the wrong language | Click **English** or **ไทย** at the bottom left of the window, or in **Settings**. OLIV types both either way. |
| You use right Option for something else | Choose another key in **Settings**. |
| A name or number is wrong | It happens, so read before you send. Add names to **My words**. |

Still stuck? Open **Settings › Advanced**, copy the **Details for support** under **Help** and paste them into a [new issue](https://github.com/chayapats/oliv/issues/new/choose), in Thai or English. They contain no recordings and nothing you dictated. Issues are public.

## Updating from 0.2.2

Click the little microphone in the menu bar and choose **Check for Updates…**. After the update, press **Download (4.0 GB)** in OLIV's window to get OLIV X1, one time only. The words you added, your keys and your other settings stay. The files of older versions aren't needed any more: you can remove them in **Settings › Advanced**. If they take the room OLIV X1 needs, OLIV offers to remove them first.

Groq and the list of speech engines are gone. There's nothing to choose any more: OLIV X1 does it all on your Mac. [Everything that changed](CHANGELOG.md)

## Use an OLIV server

Most people can skip this. If you already have the address and key of an OLIV API server, open **Settings**, choose **A server** instead of **This Mac**, enter them, and press **Test and use this server**. What you say and the words you taught OLIV then go to that server. Typing English from Thai speech still happens on your Mac, so it needs the 4.0 GB download. New lines by voice, and seeing your words while you speak, work only with **This Mac**. Developers can read [how the API works](server/docs/PUBLIC-API.md).

## For developers

You need Xcode, [Rust](https://rustup.rs) and [Homebrew](https://brew.sh) on an Apple Silicon Mac.

```bash
brew install xcodegen ripgrep
xcodebuild -downloadComponent MetalToolchain
bash scripts/build_app.sh   # makes build/OLIV.app
bash scripts/test.sh
```

The Mac app is in `macos/` (Swift) and `rust/` (text processing). To help, in Thai or English, start with [CONTRIBUTING.md](CONTRIBUTING.md). Please report security problems [privately](SECURITY.md).

## Credits and licences

OLIV's code is open source under the [MIT licence](LICENSE), © 2026 Chayapat Sriwattanachote.

OLIV X1 is built on [Typhoon Whisper Turbo](https://huggingface.co/typhoon-ai/typhoon-whisper-turbo) by SCB 10X, which is based on OpenAI's Whisper, and on [Gemma](https://ai.google.dev/gemma) by Google. The model has [its own page and licence](https://huggingface.co/chayapats/oliv-x1). OLIV also uses [MLX Swift](https://github.com/ml-explore/mlx-swift) and [Sparkle](https://sparkle-project.org); the licences of everything inside the app come with it.

OLIV stands for **O**ffline **L**ocal **I**nference **V**oice.

<div align="center">

<img src="docs/img/mascot/thanks.webp" alt="OLIV says thank you" width="130">

**Thank you for reading. Now give your fingers a rest!**

</div>
