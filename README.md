<p align="center"><img src="docs/screenshots/logo.png" width="96" alt=""></p>

<h1 align="center">Nookshaw</h1>

<p align="center"><b>Describe it. Dig it up.</b><br>
Search the files on your computer by what's in them, with Google DeepMind's
<a href="https://huggingface.co/google/embeddinggemma-2">EmbeddingGemma 2</a>.</p>

<p align="center"><b><a href="https://github.com/spb722/nookshaw/releases/latest">Download for Mac</a></b> (Apple Silicon, macOS 14 or later) · <a href="#install">how to install</a><br>
<sub>Free and open source. Everything runs on your computer.</sub></p>

<p align="center"><img src="docs/demo.gif" width="800" alt="Nookshaw on a Mac: &quot;Sachin playing Rubik's cube&quot; finds a 2012 phone video at the moment it happens and plays it in Quick Look; &quot;laptop mouse invoice Amazon&quot; finds the right page of an Amazon invoice, a Logitech MX Master 2S mouse for ₹3,997."></p>

<p align="center"><sub>The Mac app's new look, in light and dark:</sub></p>

<p align="center"><picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/02-search-panel-results-dark.png">
<img src="docs/screenshots/02-search-panel-results-light.png" width="780" alt="Nookshaw's search panel on a Mac: the search for &quot;payment error&quot; finds a screenshot by the words on it, with a preview, why it matched, and Open and Show in Finder.">
</picture></p>

<p align="center">
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/03-search-window-dark.png">
<img src="docs/screenshots/03-search-window-light.png" width="420" alt="The search window: &quot;meeting notes&quot; finds a document by its text, with type filters and a preview of the passage that matched."></picture>
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/27-clipboard-window-dark.png">
<img src="docs/screenshots/27-clipboard-window-light.png" width="168" alt="Clipboard history: a pinned link and recent copies, with the app each came from."></picture>
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/25-meetings-window-dark.png">
<img src="docs/screenshots/25-meetings-window-light.png" width="184" alt="Today's meetings: the next one highlighted, each with a Join button."></picture>
</p>

**You know it's on your laptop somewhere.** A screenshot of an error, the invoice for that mouse, a video from years
ago. But it's called `IMG_4821.png`, or `final_final_v2.pdf`, or it's sitting in `untitled folder (7)`, and you never
sorted any of it. Nookshaw is for the rest of us: you don't organize anything. Describe what's *in* the file, in your
own words, and it digs it up.

It reads what's inside your files, not only their names: the text in a PDF, what a photo shows, the words on a
screenshot, what's said in a recording, what happens in a video. It does that with
[EmbeddingGemma 2](https://huggingface.co/google/embeddinggemma-2), the multimodal model Google DeepMind released in
October 2026, which puts text, images, audio and video in one shared space, so "a dog on the beach" lands right next to
the photo of one. The model knows more than 100 languages, it's open (Apache 2.0), and at 740M parameters it runs on a
laptop, on your laptop, with no cloud.

Pick the folders once. Nookshaw indexes them in the background and keeps up as new files arrive, so the screenshot you
took a minute ago is already findable.

## What you can find

- "Sachin playing Rubik's cube" opens a 2012 phone video at the moment it happens
- "laptop mouse invoice Amazon" goes straight to page 2 of the invoice, where the mouse is
- "zebra in a video" opens the clip at the moment the zebra shows up
- "where they talk about sleep" jumps to that minute of a podcast
- "the clause about pets in the lease" shows the PDF page
- "payment declined error" finds the screenshot, by the words on it
- a search in English finds a note written in Bengali, Arabic or any of the model's 100+ languages, and the other way
  around
- "code: retry a failed call with backoff" finds the function in your projects, if you turn on code search

Exact words count too. Invoice numbers, error codes and names are matched as written, in file names and document text,
so a search gets both the meaning and the exact string. On a Mac that includes the text inside screenshots.

## Private

Your files are yours, and they stay on your Mac. Nookshaw reads them on your computer, keeps its index on your
computer, and searches on your computer. It goes online once, to download the model, and never uploads anything
about your files. No account, no telemetry, nothing to sign up for.

The optional AI features (see AI) run locally too. They send file text to a cloud service only if you pick one, and
they ask you every time.

## Install

On a Mac with Apple Silicon (M1 or later) and macOS 14 or later:

1. Download `Nookshaw-<version>.dmg` from the [latest release](https://github.com/spb722/nookshaw/releases/latest).
2. Open the DMG and drag **Nookshaw** onto **Applications**.
3. Open Nookshaw from Applications. macOS blocks it the first time (see below). After you allow it once, it opens
   normally.

Windows and Linux builds come later. You can also [build it from source](#build-from-source).

### Getting past "Apple could not verify Nookshaw"

Nookshaw isn't signed with a paid Apple Developer ID or notarized by Apple yet, so Gatekeeper (the macOS check on
downloaded apps) stops it the first time. The app is the same code as this repository. Allow it one of two ways:

**System Settings (no Terminal):**

1. Open Nookshaw. When macOS says it can't verify the app, click **Done** (not Move to Trash).
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Next to "Nookshaw was blocked to protect your Mac", click **Open Anyway**, enter your Mac password, then click
   **Open Anyway** again.

**Terminal (one command):** this removes the "downloaded from the internet" mark that triggers the check.

```sh
xattr -dr com.apple.quarantine /Applications/Nookshaw.app
```

If macOS says the app "is damaged and can't be opened", the Terminal command fixes it too. The app isn't damaged:
that message is how macOS describes some unsigned downloads.

### Permissions it asks for

Nookshaw asks only when you first use the feature that needs it. You can change each one later in **System Settings
→ Privacy & Security**.

| Permission | Asked when | Needed for |
|---|---|---|
| Desktop, Documents, Downloads, removable drives | You add one of those folders to index | Reading the files you chose |
| Accessibility | You first use Keyboard Lock or Paste in Clipboard History | Blocking keys, pressing ⌘V for you |
| Calendars | You turn on Meetings | Showing upcoming meetings and join links |
| Automation (QuickTime Player) | You open a recording at the moment that matched | Jumping to that moment |

On first launch Nookshaw downloads the search model once. After that, indexing and search run on your Mac.

Because these builds aren't signed with a Developer ID, macOS may ask for some permissions again after you install a
new version.

## Using it

| Mac | Windows and Linux | What it does |
|---|---|---|
| ⇧⌘Space | Ctrl+Shift+Space | Opens the search panel from any app (you can change it) |
| ↓ ↑ | ↓ ↑ | Moves through the results |
| ↩ | Enter | Opens the result: PDFs at the page, recordings and videos at the moment, code in your editor at the line |
| Space | Space | A big preview, at the page or moment (once you've moved to a result) |
| ⌘↩ | Ctrl+Enter | Shows it in Finder, Explorer or your file manager |
| ⌘C | Ctrl+C (in the window) | Copies the file, to paste anywhere |
| ⌘O | Ctrl+O | The same search in a bigger window, with a picture grid and filters |

Nookshaw lives in the menu bar on a Mac and in the tray on Windows and Linux, where you can see how indexing is going,
pause it, or open Settings. Opening it from the Start menu or your app list shows the search window.

A few things differ by system:

- On a Mac, a video opens at its moment in QuickTime Player (macOS asks once whether Nookshaw may control it) or IINA,
  and a PDF opens in Preview with your words in its search. On Windows and Linux, PDFs open at the page in your PDF
  viewer if it's one that can be told a page (Edge, Chrome, Firefox, Acrobat, SumatraPDF, Evince, Okular), and
  recordings and videos at the moment in VLC, mpv or MPC-HC. Other apps open the file from the start; the big
  preview plays it from the moment either way.
- On GNOME and KDE under Wayland, which don't let apps set their own shortcuts, Nookshaw adds Ctrl+Shift+Space to the
  desktop's keyboard settings during setup, and you change it there. On other Wayland desktops, Settings shows the
  command to give a shortcut of your own.
- On GNOME, the tray icon needs the AppIndicator extension, which Ubuntu includes. Without it, the window's ⋯ menu has
  the same items.

## Keyboard Lock

To wipe a Mac's keyboard without typing into whatever is open, choose **Lock Keyboard for Cleaning** in Nookshaw's menu.
Every key it can catch stops reaching your apps (letters, modifiers, function keys, and media, volume and brightness
keys where macOS hands them to apps), and Nookshaw's own shortcuts are off too. The mouse and trackpad keep working.

- **Unlock:** press Esc 5 times within 3 seconds. Other keys pressed in between don't reset the count, and holding Esc
  counts once. Or click **Unlock** on the screen, or choose **Unlock Keyboard** in the menu.
- **On screen:** every display says how to unlock, how many Esc presses it has counted and how long until it unlocks by
  itself. Settings → Keyboard Lock can make it solid black instead, so dust shows.
- **Safety nets:** it always unlocks by itself, after 2 minutes unless you choose between 30 seconds and 10 minutes in
  Settings. It also unlocks when the Mac sleeps, the display sleeps, the screen locks or you switch user, and when
  macOS turns the block off and it can't be kept on.
- **Shortcut:** none by default. You can set one in Settings; pressing it while locked does nothing.
- **Permission:** blocking keys needs Accessibility access. The first lock shows a short guide with a button to the
  right page of System Settings; until you allow it, nothing is locked. Nookshaw uses the access only during a lock and
  doesn't record what you type.
- **Costs nothing in between:** nothing listens, polls or runs until you start a lock, and all of it stops when it ends.

macOS doesn't let any app block these, so they may still act during a lock: the power button and Touch ID, password
fields of other apps while they have secure input on (Nookshaw warns you on the lock screen if one does), some system key
combinations such as Force Quit or Lock Screen on some macOS versions, and the hardware Fn/Globe key's own actions
(emoji, dictation).

## Drop Shelf

The Drop Shelf is a small floating window for collecting things from many places before you drop them all into one
email, chat or folder. Choose **Drop Shelf** in the menu-bar menu (or set a shortcut in Settings → Shelf; there's none
by default), or drop files straight onto the menu-bar icon.

- It holds files and folders, text, images and links. Drag them onto it; a search result's right-click menu has
  **Add to Shelf** too. The same file or link is only kept once.
- Files stay where they are: the shelf only remembers where they live (and follows them if you rename or move them on
  the same disk). Dragging out always copies, never moves.
- Click, ⌘-click, ⇧-click or **Select All**, then drag the selection out, or drag **Drag All** to take everything at
  once. Items stay on the shelf afterwards, so you can drop the same set in several places.
- A file that was deleted or is on a disk that isn't connected shows dimmed as **Missing** and can't be dragged. The
  shelf checks this when it opens, never in the background.
- Remove takes items off the shelf and Clear Shelf (it asks first) empties it; neither touches your files.
- It floats above other windows, on every Space and next to full-screen apps, without taking the keyboard from the
  app you're in. Closing it just hides it.
- What it holds is kept until you clear it, across restarts, in `~/Library/Application Support/Nookshaw/Shelf/`
  (`shelf.json`, plus text and images you dropped, under `drops/`), readable only by you and never sent anywhere.

## Terminal

On a Mac, the `nook` command reaches the running Nookshaw from the terminal. In Settings → General, **Install** under
"Command-line tool" puts a link at `~/.local/bin/nook` (no password needed). If that folder isn't on your shell's
PATH, Settings shows the line to add to `~/.zprofile`: `export PATH="$HOME/.local/bin:$PATH"`. Nookshaw never edits
your shell files, and **Uninstall** removes only its own link. If you move the app, Settings offers **Repair**.

```sh
nook open tax return 2024         # the search panel, with the words typed in
nook find quarterly report -n 5   # the best matches, one path per line, with the page, time or lines
nook find --code parse header     # the code index
nook find invoice --json          # JSON for scripts (the rows of `nook search --json`)
nook open --launch                # start Nookshaw first if it isn't running
nook clip                         # the latest 20 clips, numbered, one line each (--full: all of each)
nook clip search invoice          # the clips that match, with their numbers
nook clip copy 3                  # clip 3 back on the clipboard; nothing is printed
nook clip clear                   # empty the history, pinned clips stay (asks first; scripts add --yes)
nook help find                    # one command's usage
nook completion zsh > ~/.zfunc/_nook    # zsh completion (with fpath=(~/.zfunc $fpath) before compinit)
```

The features have commands too. Each does what its menu item or window does, with the same rules:

```sh
nook lock                         # lock the keyboard for cleaning (Esc 5 times within 3 s unlocks)
nook next                         # your next meeting, with its time and link
nook meetings                     # the rest of today's meetings, numbered
nook join 2                       # open meeting 2's link (no number: the next meeting)
nook shelf add report.pdf notes/ # put files on the drop shelf (only referenced, never opened or run)
nook shelf list                   # what's on it; `nook shelf` shows it, `nook shelf clear` empties it
nook dupes ~/Pictures             # duplicate files in your Nookshaw folders (or one of them); never deletes
nook ask "when does my lease end?"    # ask your files with the local AI model; the answer streams, then its sources
```

- `lock` needs Nookshaw to have Accessibility permission; without it, it exits 5 and says where to turn it on.
- `next`, `meetings` and `join` need Meetings turned on and calendar access (else exit 5), and exit 7 when there's no
  meeting left.
- `dupes` runs the Duplicates window's own scan and follows the same power rules, so it may print "waiting: on
  battery" and carry on when it may. Deleting stays in the Duplicates window, behind its confirmation.
- `ask` needs AI turned on and the local model (else exit 5), and the local model follows the power rules: when the
  Mac is too warm or on battery it exits 5 rather than ask. With a cloud provider, `nook ask` exits 5 too: Nookshaw shows
  what it would send and asks before anything goes to a cloud service, and that happens in its Ask window, not in a
  terminal. Nothing in your files: exit 7.
- `--json` works with each of them; progress and errors go to standard error.

`nook clip` exits 5 while clipboard history is off. Clipboard output can contain sensitive text, such as a password
copied by mistake, and whatever the terminal prints stays in its scrollback and in any shell log.

The commands talk to Nookshaw over a socket only your user account can open (`~/Library/Application Support/Nookshaw/
control.sock`, gone when Nookshaw quits); they can't run programs or shell text. Exit codes: 0 done, 1 error, 2 wrong
usage, 3 Nookshaw isn't running, 4 not in this version, 5 turned off or missing a permission, 6 `nook` and Nookshaw don't
match, 7 nothing found.

## Clipboard History

On a Mac, Nookshaw also keeps a private history of what you copy: text, links, pictures and files. Clipboard History… in
the menu bar opens it, or a shortcut you set in Settings → Clipboard (there's none by default). Type to filter it by
words, in the text, links, file names, the app it came from and the words in copied screenshots; with the model
downloaded it also finds items by meaning. Then:

| Key | What it does |
|---|---|
| ↩ | Pastes the item into the app you were in |
| ⌘C | Copies it back, as the picture, file, link or text it was |
| ⌘P | Pins it: pinned items are kept until you delete them |
| ⌘⌫ | Deletes it |
| Esc | Closes the window |

You can also drag any item into another app: a picture lands as an image file, a file item as its files, a link as
its address. Items move to the top when you copy them again, instead of showing up twice.

- **Private.** It never saves a copy that the app marks as secret or temporary, which is what password managers
  do, and never records copies made while 1Password, Bitwarden, KeePassXC, Passwords, Keychain Access, Dashlane,
  LastPass or Enpass is in front. You can add or remove apps, and pause recording from the menu bar (it stays paused
  after a restart).
- **On this Mac only.** The history is in `~/Library/Application Support/Nookshaw/Clipboard.noindex`, left out of Time
  Machine and Spotlight, and nothing from it is ever sent anywhere. File items point to your files; they're never
  copied, so a file you delete shows as missing.
- **Kept for 7 days** by default (1, 7, 30 or 90 days, or forever). Older items go within the hour, and right away
  when you pick a shorter time. Clear History deletes everything, pinned items only if you tick that box.
- **Light.** It checks whether the clipboard changed twice a second and reads it only when it did, and stops while
  the screen is off. Reading text in pictures and working out meaning wait for a batch, on power, never as you copy.
- **Paste** presses ⌘V for you, so macOS asks for Accessibility access (System Settings → Privacy & Security →
  Accessibility). Without it, Paste copies the item and you paste it yourself.

Everything is in Settings → Clipboard: recording on or off, pause, how long to keep items, the apps never recorded,
reading text in pictures, the shortcut (none by default; a combination like ⇧⌘V stops doing Paste and Match Style in other apps while Nookshaw has it) and Clear History.
An item's right-click menu also has **Add to Shelf** (its text, link, picture or files go on the Drop Shelf) and,
while AI is on, **Summarize**. From the terminal, `nook clip` lists, searches, copies back and clears the history
(see Terminal).

## What it reads

Only the folders you choose:

- pictures and screenshots (JPEG, PNG, HEIC, WebP and more), by what they show, and on a Mac screenshots by their text
  too
- PDFs, page by page, scans included. A long one gets its first 30 pages right away and the rest once everything
  else is in (up to 5,000 pages a file)
- documents: txt, md, rtf, docx, odt, html, and on a Mac doc, long ones the same way. Text that's mostly numbers,
  like a data export, is matched by its exact text only
- audio of any length: the model listens to 30 seconds at a time, so Nookshaw takes overlapping 30-second windows and a
  match points to its moment
- video of any length: a frame every few seconds, one per shot, plus the soundtrack the same way as audio

Outside the folders you pick for code search, it never reads code, and inside a code project (a folder with `.git`,
`package.json` and the like) it reads only screenshots. It never reads keys, certificates, password files, hidden
folders like `.ssh`, apps or caches. It skips folders that look like datasets, and never downloads files that only
live in the cloud (iCloud on a Mac, OneDrive on Windows). You can skip more folders or file types in Settings. Nookshaw
only reads your files; it never changes, moves or uploads them.

The first pass happens once. On a Mac it takes a few minutes for a few hundred files and can take an hour for a big
Downloads folder. On Windows and Linux, Nookshaw runs the model on the graphics card where that's faster and on the
processor otherwise; on a processor alone a picture takes a few seconds (about five on a 2017 laptop's Core i5), so a
large photo library can take hours, which is why setup shows the time first. After that, a new file is searchable a
few seconds after it lands.

## Code

EmbeddingGemma 2 reads code too, so Nookshaw can search your projects. Code search is off until you turn it on, in
Settings → Code or during setup, for the folders you pick. Each repo shows how long reading it takes and how much room
its index needs. Then start a search with `code:` and say what the code does, or type a name that's in it:

- "code: retry a failed call with backoff" finds the function, whatever it's called
- "code: refreshAccessToken" goes to the line that defines it, not the places that call it
- "code: plot how many examples each class has" finds the notebook cell

Results open in your editor at the line: Zed, VS Code, Cursor, Sublime Text, JetBrains IDEs and a few more, Xcode on
a Mac and Notepad++ on Windows (pick one in Settings). Code has an index of its own and never shows up in other
searches. Nookshaw reads source files, notebooks (without their outputs) and a repo's own docs. It skips what git
ignores, vendored and generated code, data files, and anything that looks like a key or a password. While you're
working on code, the index catches up a minute after things go quiet.

On a Mac, reading code takes about 20 seconds for a small app, and about 20 minutes and 130 MB of index for all of
llama.cpp.

## Find Duplicates

On a Mac, choose **Find Duplicates…** in the menu bar (or in Settings → Duplicates) to look for copies among the files
Nookshaw has indexed. It runs only when you press Scan, never in the background, and no AI model runs:

- **Exact copies** have the same bytes. Only files that share a size are read, and files that only live in the cloud
  are never downloaded.
- **Look-alikes** are pictures and screenshots (and short documents) whose meaning is almost the same, such as the same
  photo saved again or resized. They come from what the index already knows, so nothing is read again. A slider sets
  how alike they must be.

You can narrow a scan to one folder or a few kinds of file. The scan waits while the Mac is in Low Power Mode, warm, or
on battery with "Index on battery power" off, and goes on by itself after. Each group suggests a copy to keep: the one
in a folder you prefer (Settings → Duplicates), else the oldest. Exact copies start ticked; look-alikes never do. Space
shows a file in Quick Look, and ⌘↩ shows it in Finder.

**Move to Trash** asks first and only ever moves files to the Trash, never deletes them, so you can put them back. It
always keeps one copy of each group, and it skips any file that changed since the scan.

## Meetings

On a Mac, Nookshaw can show your next meetings in the menu bar and join one in a click. It reads the calendars the Mac
already has, so there's nothing to sign in to:

1. Add your Google, Exchange (Outlook) or iCloud account in System Settings → Internet Accounts, with Calendars on.
   Calendar.app shows the same meetings.
2. Turn on Settings → Meetings → Show upcoming meetings. macOS asks once for access to your calendars; allow full
   access. If you said no, the tab's Open System Settings… goes to Privacy & Security → Calendars, where you can turn
   Nookshaw on.
3. Uncheck calendars you don't want, like holidays or birthdays. New calendars come checked.

The menu then has "Next up": what's on now and the next meetings today, or tomorrow's first one, and Meetings… opens
today's and tomorrow's in a window. Join opens Google Meet, Teams and Webex in your browser and Zoom in its app when
it's installed. Declined and cancelled meetings are left out.

Meetings is off until you turn it on, and until then Nookshaw doesn't touch your calendars. Meetings stay in memory on
your Mac: Nookshaw doesn't save them, send them anywhere or write them to its log.

The same tab has these options, all off until you turn them on:

- **Remind me before meetings**: a notification shortly before each meeting, "1 min before" unless you pick another
  time under Remind me (from "At start time" to "15 min before"). It has a Join button when the meeting has a link,
  and clicking the notification opens the meeting's details. There are no reminders for declined, cancelled or all-day
  meetings, and none twice for the same meeting, even after Nookshaw restarts; a moved meeting is reminded at its new time.
  macOS asks whether Nookshaw may show notifications when you first turn this on (never before), and if they're blocked
  the tab says so, with Open Notification Settings…. Focus and Do Not Disturb apply as for any app. Nookshaw keeps only
  each reminded meeting's calendar id and start time, to know it was reminded, for two days.
- **Show a countdown in the menu bar**: "Standup in 5 min" next to the Nookshaw icon, from 15 minutes before a meeting
  (or what you pick under Starting) until it starts.
- **Related files**: a meeting's details (from a reminder, or from a meeting without a link in the menu) list your
  own files that look related to it. Nookshaw searches its index on this Mac for the meeting's title and notes, with
  links, "Join Zoom Meeting" text, dial-in numbers, meeting IDs and passcodes left out; attendee names only with
  Include attendee names when finding related files. You can edit the search text and press Return; the meeting
  itself never changes. Results work like search results: double-click to open, drag them out, or right-click for
  Show in Finder, Copy and Quick Look. It's Nookshaw's usual local search (words plus meaning), with no AI model, and it
  runs only when you open a meeting's details, never in the background.

Nookshaw plans reminders with one timer set for the next thing that has to happen, so it does nothing between meetings.

## AI (optional)

On a Mac, Nookshaw can also answer questions about your files, with an AI model that runs on your computer. It's off
until you turn it on in Settings → AI, and then it does only what you start:

- **Ask Your Files…** answers a question from the passages search finds, with numbered sources that open the page,
  moment or line. When your files don't say, it answers "Not found in your files" instead of guessing.
- **Summarize** a search result, or a clipboard item, and **Check This File…** for a yes/no or a value ("is it
  signed?", "how much is the deposit?"), shown with the sentence that says so. A quote the model makes up is marked
  unverified, never shown as the file's.
- **Categorize Files…** tags a folder's files one at a time (Invoice, Receipt, Contract…); search them with
  `tag:invoice`. You can pause, resume or cancel it.
- **Suggest Name…** proposes file names, screenshots especially. Nothing is renamed until you confirm the list, and
  Undo Last Rename puts the names back.

- **Off by default.** With AI off there is no model, no helper process, no AI menu item and no AI data.
- **Local first.** The local model is [Qwen3-4B-Instruct-2507](https://huggingface.co/Qwen/Qwen3-4B-Instruct-2507)
  (Apache 2.0) in 4-bit (Q4_K_M, 2.5 GB), on the same llama.cpp as search. It downloads only when you press Download
  in Settings → AI, is checked by size and SHA-256, and Remove deletes it. It runs in a helper process that starts on
  your request and quits 2 minutes after the last one, so its memory (about 4 GB) goes back to the system. On an M3 Max
  it writes about 50 tokens a second.
- **Cool and quiet.** It never runs in the background. When the Mac is warm or in Low Power Mode it asks first, and
  refuses when it's too hot. A categorize batch pauses when the Mac is warm, in Low Power Mode or on battery (unless
  "Index on battery" is on), and goes on later.
- **Cloud only if you choose it.** You can point it at an OpenAI-compatible service or Anthropic instead, with your
  own API key (kept in the Keychain). Before anything is sent, Nookshaw shows which service gets which files and waits
  for you to confirm, once per question or once per batch, and every answer is labelled with where it came from.
  `nook ask` uses the local model only.

## How it works

```
your folders ─► readers that turn files into pictures, text and sound
             ─► EmbeddingGemma 2 on llama.cpp, in a helper process that quits when it's done
             ─► one SQLite file: a vector for every picture, page, passage, video frame and 30 s of sound,
                plus a keyword index (code search keeps a second one, for code)
your words   ─► the same model's text part (~250 MB, only while you search) ─► nearest vectors + exact words
```

Nookshaw runs ggml-org's 8-bit build of EmbeddingGemma 2 through [llama.cpp](https://github.com/ggml-org/llama.cpp): on
the Mac's GPU with Metal, and on Windows and Linux on the GPU with Vulkan when a quick check at setup finds it faster
than the processor and getting the same results. Every vector lives in the same 768-dimensional space, which is why
one query can rank a video frame against a PDF page. A search embeds your words in milliseconds and compares them with
everything in the index. Exact-word matches get a boost, because no embedding holds an invoice number exactly.

The search engine is the same Swift code on every system. On a Mac it reads files with macOS's own frameworks (ImageIO,
PDFKit, AVFoundation, and Vision for the text in screenshots) and the app is SwiftUI. On Windows and Linux it reads
them with PDFium, ffmpeg, stb and miniz, and the app around it is built with [Tauri](https://tauri.app).

The index remembers which model version made its vectors. An update that leaves the vectors unchanged keeps your
index, and a test checks every llama.cpp update against stored reference vectors before it ships.

## Build from source

On a Mac you'll need Xcode 26, git, and CMake (or `uv`) for llama.cpp. If `xcode-select -p` shows the Command Line
Tools, switch to Xcode first (`sudo xcode-select -s /Applications/Xcode.app`): they lack the SwiftUI and Swift Testing
macros the build needs.

```sh
git clone https://github.com/spb722/Nookshaw && cd Nookshaw
scripts/build-llama.sh            # llama.cpp at a pinned tag, with a one-line patch (a few minutes)
swift build -c release && swift test
./build.sh                        # → build.noindex/Nookshaw.app
```

On Windows and Linux you'll need Swift 6.4, Rust and Node; on Windows also Visual Studio's C++ build tools, with the
commands run in Git for Windows' bash. `scripts/fetch-vendor.sh` and `scripts/build-llama.sh` get the libraries, then
`scripts/package-linux.sh` makes the .deb and the AppImage, and `scripts/package-windows.sh` the installer.
[The packages workflow](.github/workflows/packages.yml) has every step, down to the packages each system needs.

There's also a command-line tool, `.build/release/nook`, that indexes, searches and runs the evals from the terminal
(`nook --help`). `scripts/make-testbed.sh` builds a folder of test files to try it on on a Mac (it needs ffmpeg), and
`evals/` holds the queries ranking changes are measured with.

## FAQ

**How is this different from Spotlight or Windows Search?** They find files by their names, text and metadata. Nookshaw
also finds them by what they show or say, and takes you to the page or moment. They work fine side by side.

**What's different on Windows and Linux?** The search is the same: the same model, the same results. Two things are
missing for now. The text inside screenshots isn't read yet, so a screenshot is found by what it shows rather than by
an exact code typed into the search. And doc files from old Word versions, RAW photos and SVG pictures are only read
on a Mac.

**Why is the download 865 MB?** That's the model: the text part (310 MB) and the image and audio encoders (555 MB).
The app itself is about 20 MB on a Mac, and on Windows and Linux 40 to 140 MB depending on the package, since those
carry their own PDF, video and image readers.

**Will it slow my computer down?** Only the first pass is heavy. After that it reads new files only. The model runs in
a separate process that quits when it's done, and the search side only loads while you're searching.

**Which languages?** The model knows more than 100, and Nookshaw searches in all of them, across languages too. The evals
cover only English, Bengali and Arabic because those are the languages of the files Nookshaw was tested on, and Google
notes that the model isn't equally strong in every language. Two limits apply to exact words, not to meaning: the
text inside screenshots is read only on a Mac, by Apple's text recognition, which knows about 25 languages, and
languages written without spaces, like Chinese, Japanese and Thai, aren't split into words.

**How do I remove it?**
On a Mac, quit it, then delete Nookshaw.app and `~/Library/Application Support/Nookshaw`, which holds the model and the
indexes. Its settings are in `~/Library/Preferences/com.spb722.Nookshaw.plist`.
On Windows, uninstall it in Settings → Apps; tick "Delete the application data" to remove the model and the index too.
On Linux, `sudo apt remove nookshaw` (or delete the AppImage), then delete `~/.local/share/nookshaw` (the model and the
index), `~/.config/com.spb722.Nookshaw`, `~/.local/share/com.spb722.Nookshaw` and, if it opened at login,
`~/.config/autostart/Nookshaw.desktop`. On GNOME, also remove its shortcut in Settings → Keyboard.

## Thanks

Nookshaw is built on [EmbeddingGemma 2](https://huggingface.co/google/embeddinggemma-2) by Google DeepMind (Apache 2.0)
and [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT). The Mac app uses [Sparkle](https://sparkle-project.org)
(MIT) for updates. The Windows and Linux app is built with [Tauri](https://tauri.app) (MIT or Apache 2.0) and reads
files with [PDFium](https://pdfium.googlesource.com/pdfium/) (BSD), [FFmpeg](https://ffmpeg.org) (LGPL),
[stb](https://github.com/nothings/stb) (public domain) and [miniz](https://github.com/richgel999/miniz) (MIT). Their
license notices ship with the app.

Nookshaw isn't affiliated with Google, Apple or Microsoft. Gemma is a trademark of Google LLC; Mac and Spotlight are
trademarks of Apple Inc.; Windows is a trademark of Microsoft Corporation.

## License

MIT
