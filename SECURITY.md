# Security Policy

## Supported versions

Only the **latest GitHub release** of OLIV is supported.

## What this app touches

OLIV is a macOS menu-bar dictation app. It holds a push-to-talk hotkey, records
the microphone while that key is down, transcribes on-device, and pastes into
the frontmost app (Accessibility / Input Monitoring). Recordings leave the Mac only
if someone chooses to use an OLIV API server, with its address and their own key.

Please treat anything that could leak audio, transcripts, API keys, or
unexpected network calls as a security issue.

## Reporting a vulnerability

**Do not open a public issue** for security reports.

Use GitHub's private [vulnerability reporting](https://github.com/chayapats/oliv/security/advisories/new)
with a description, impact, and how to reproduce.

You should hear back within a few days. Please give time to ship a fix before
any public disclosure.

The details for support (Settings › Advanced › Help) are meant for ordinary bug
reports: they do not include transcripts, API keys or your account name. Do not attach recordings or secret keys to a
public issue.
