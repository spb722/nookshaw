# Contributing to Nookshaw

Thanks for your interest in Nookshaw. It's a small project with one maintainer and a plan for where it's going, so a few
notes up front save everyone time.

## Open an issue first

Please open an issue before you write any code, for a fix as much as for a feature. The same fix or feature may already
be in progress and not pushed yet. An issue gets you a clear "yes", "not now" or "here's how it should fit" before you
spend an evening on it. A pull request that arrives without one may be closed with a link back here.

## Pull requests

Once an issue says go:

- Keep it to one fix or one feature, with the reason in the description.
- Make sure `swift test` passes, and `cargo test` in `shell/src-tauri` if you change the Windows and Linux app.
- If it changes what search returns, run the evals in `evals/` before and after (see "Build from source" in the
  README) and include both results.
- For speed or memory changes, measure before and after on the same computer.

Nookshaw keeps everything on your computer, so changes that send data elsewhere, like telemetry or cloud services, aren't a
fit.

The optional AI (Settings → AI) is the one place that can talk to a cloud service, and only on the user's terms. Keep
these true in any AI change:

- **Opt-in.** AI is off by default, and off means nothing at all: no model, no helper process, no Keychain read, no
  `ai.sqlite`, no AI menu items. Every action goes through `AIActions` (`Sources/NookshawApp/AI`), which checks the
  switch, the power rules and the disclosure; windows, menus and `nook ask` call it rather than a provider.
- **Local first.** The default is the local model (Qwen3-4B-Instruct-2507, Q4_K_M, pinned in `ModelFiles.ai`). It
  downloads only from its Download button and runs in `nook generate-worker` only for a request the user made, then
  quits when idle. Nothing AI runs in the background.
- **Cloud disclosure.** Cloud code stays in its own files (`CloudLLM.swift`, `APIKeyStore.swift`). Before any file
  text is sent, the user sees the service and the files and confirms; nothing goes out without that, and local-only
  mode makes no network requests (`AINetworkTests`).
- If you change a prompt or the model, run `nook eval-llm evals/llm <model.gguf>` before and after and include both
  results (`--fake` checks the run itself without a model). The model's checksum test runs when the file is in
  `.dev/ai-models/` or `NOOKSHAW_AI_MODEL` points at it.

## Where things are

The search engine in `Sources/NookshawKit` is the same Swift code on every system; what differs by system lives in its
`Platform/Apple` and `Platform/Portable` folders. The Mac app is `Sources/NookshawApp` (SwiftUI). The Windows and Linux
app is `shell/` (Tauri: Rust, with plain HTML and JavaScript for its windows), which runs the engine as a helper
program. `scripts/` builds llama.cpp, ffmpeg and the packages, and `.github/workflows/packages.yml` shows every step of
the Windows and Linux builds. "Build from source" in the README gets you started.

The keyboard lock needs Accessibility access, which macOS ties to the app's signature. An unsigned or ad-hoc signed dev
build gets a new one with each rebuild, so after rebuilding, remove Nookshaw from System Settings → Privacy & Security →
Accessibility and allow it again (the lock's guide opens that page). Test runs never need it: the `-debugLock*` hooks
in `DebugHooks+KeyboardLock.swift` run offscreen on a simulated block and never make the real event tap.

## What to expect

Nookshaw is maintained alongside a day job and other projects, and most of the time it gets goes into the plan for where
it's headed, so replies can take a few days, sometimes longer. A quiet week means busy, not ignored, and every issue
gets an answer, even if it's "not now".

Not every pull request will be merged, even good ones. The project has a direction, and some changes won't fit it.
Others get reworked or rewritten to fit work in progress, and when that happens you'll be credited in the release
notes.

## Reporting a bug

Helpful reports include your computer (on a Mac its chip and memory; on Windows and Linux its processor and graphics
card), the system and Nookshaw versions (on Linux also the desktop, like GNOME or KDE, and Wayland or X11), what you did
or searched for, and what you expected instead. Logs are in:

- Mac: `~/Library/Application Support/Nookshaw/index.noindex` (`app.log` and `indexer.log`)
- Windows: `%LOCALAPPDATA%\com.spb722.Nookshaw\logs`, and `worker.log` in `%LOCALAPPDATA%\Nookshaw\index`
- Linux: `~/.local/share/com.spb722.Nookshaw/logs`, and `worker.log` in `~/.local/share/nookshaw/index`

They can contain file names and your searches, so look through them before you paste.

For a security problem, please use "Report a vulnerability" on the Security tab instead of a public issue.
