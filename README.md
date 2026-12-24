# One

**[Download One 1.1 · Latest desktop preview](https://github.com/palvimaki/one-public/releases/tag/v1.1.0-pre.1)** · [All versions](https://github.com/palvimaki/one-public/releases)

One is a native plain text editor for Mac, Windows and Linux. Start typing, close the window and pick up where you left off. One saves drafts and their history on your computer.

- **Basic editing works offline.** Write, save, search, undo, restore earlier drafts and count words without an account or internet access.
- **AI features require a connection to a model.** For answers and suggested edits, [configure a helper](#optional-assistant) that connects to a local or hosted model. One includes no model. A hosted model needs internet access.

> **Windows testing is still needed on both x64 and Arm64.** The x64 download passed a basic editing and saving test under Wine on Linux. The Arm64 download has been compiled only. Please try the [desktop checks](Desktop/Windows.md#native-checks) on a Windows machine with sample text before relying on either build.

![One Public on macOS with a sample draft about a frozen lake](Docs/Writing.png)

## Build and run

See the [Windows test checklist](Desktop/Windows.md#native-checks) and [Linux requirements](Desktop/Linux.md).

Run these commands from the repository root. The builds leave the application in the project directory. They do not install a login service or change system shortcuts.

### Mac

Use macOS 15 or later with Xcode and its command line tools. The Swift app uses AppKit and SQLite. One build contains Apple silicon and Intel executables.

```sh
Scripts/build-mac.sh
open ".build/One Public.app"
```

The default build uses a local ad hoc signature. For a second build, give the script a fresh destination such as `Scripts/build-mac.sh ".build/next/One Public.app"`. The script refuses to overwrite an existing destination.

### Windows

Use Windows 10 version 1703 or later and the Visual Studio C++ desktop tools. Open a Developer Command Prompt for x64 or Arm64. The C++17 editor uses Win32 and Rich Edit.

```bat
Desktop\build-windows.cmd
Desktop\.build\OnePublic.exe
```

The [Windows guide](Desktop/Windows.md) also covers cross-compilation with LLVM MinGW, runtime notices and tests.

### Linux

Use a C++17 compiler and an X11 or XWayland display with fonts. On Debian, install `g++`, `pkg-config`, `libx11-dev` and `libxft-dev`. The editor uses X11 and Xft directly.

```sh
mkdir -p .build
Desktop/build-linux.sh .build/OnePublic
.build/OnePublic
```

The [Linux guide](Desktop/Linux.md) covers library versions, keyboard input, display limitations and tests.

## Start writing

| Action | Mac | Windows and Linux |
| --- | --- | --- |
| New draft | Command+N | Ctrl+N |
| Second window | Document > Second Window | Ctrl+2 |
| Load or search | Command+L | Ctrl+L |
| Import | Command+O | Ctrl+O |
| Export text | Command+E | Ctrl+E |
| Ask | Command+K | Ctrl+K |
| Share preview | Command+Shift+S | Ctrl+P |
| Undo | Command+Z | Ctrl+Z |

A third draft saves and reuses the second window. Open **Load** to find earlier writing. To see the version list, use Command+Shift+H on Mac or Ctrl+H on Windows. Linux restores a bounded undo history when you reopen a draft.

All editions support text import and export, search, two windows, previous versions and copyable previews for X and WhatsApp. Mac also imports rich documents, images and scanned pages, transcribes media where on-device recognition is available, and offers image, PDF and Mail sharing. Sending mail requires a separate click on Send.

## Keep drafts private

Each edition has its own local storage.

| Platform | Default folder |
| --- | --- |
| Mac | `~/Library/Application Support/OnePublic` |
| Windows | `%LOCALAPPDATA%\OnePublic\Revisions` |
| Linux | `$XDG_DATA_HOME/OnePublic/Revisions` or `~/.local/share/OnePublic/Revisions` |

**Drafts and earlier versions are readable on disk.** Clearing a draft keeps its history. Protect your account and backups. Sync, the system-wide shortcut and external assistance are off by default.

### Optional folder sync

Choose a new private folder that your own file service keeps in sync. For example, if the shared folder is called `Writing`, configure it as follows.

1. On Mac, choose **One Public > Sync Folder** and select `Writing`. Quit and reopen the editor. It uses `Writing/Revisions` and also shares appearance settings in the parent folder.
2. On Windows and Linux, set `ONE_PUBLIC_SYNC_DIR` to the absolute path of **Writing/Revisions** before launch. These editors exchange only revisions.
3. Save a sample on one device, allow your file service to finish, then open Load on another. Simultaneous edits can appear as separate notes so you can keep both.

Turning off sync leaves earlier copies in the shared folder. Keep backups separately.

### Optional global shortcut

On Mac, choose **One Public > Global Shortcut (⌘1)** to bring One forward from any app. If no window is open, Command+1 starts a draft. While enabled, Command+1 can take over shortcuts such as switching to the first browser tab. **Enable Selection Capture** requests Accessibility permission to include selected text only when starting that draft. The [1.1 preview download](https://github.com/palvimaki/one-public/releases/tag/v1.1.0-pre.1) still uses Command+Shift+B.

On Windows and Linux, start the editor with `ONE_PUBLIC_GLOBAL_SHORTCUT=1` to request Ctrl+B. While registered, that shortcut can replace Bold in other programs. A captured selection becomes a saved draft.

## Optional assistant

Open Ask and try **word count**. This works locally on your selection or the whole draft.

For AI requests, choose a helper that connects to your model and follows the message format below. Set `ONE_PUBLIC_ASSISTANT` to the absolute path of a trusted executable before launch. On Windows use an `.exe`. On Mac you can run the app binary directly from a shell.

```sh
ONE_PUBLIC_ASSISTANT=/absolute/path/to/helper ".build/One Public.app/Contents/MacOS/OnePublic"
```

**The helper runs with your account permissions and may store or transmit data.** The first call includes your request and whether a draft and selection exist. Its answer can trigger a second call with the **full document**, even if you selected only a few words. Review replacements before applying. A change to the original draft blocks applying a stale suggestion.

App questions omit the draft. On Mac the helper receives current appearance settings and a temporary copy of the bundled Swift sources. Appearance changes are reversible. Proposed builds go through a separate build and test before activation. Inspect any proposed code before using it. Choose **One Public > App Versions** to restore an earlier version. Windows and Linux display proposals for review and include source only when you configure `ONE_PUBLIC_SOURCE` as described in the platform guides.

The editor launches the helper without arguments. Each invocation reads one JSON line on standard input and returns one successful result on standard output, then exits with status zero. A minimal exchange looks like this.

```json
{"event":"user","message":{"content":"..."}}
{"event":"result","result":{"status":"SUCCESS","response":"REPLY Hello"}}
```

The first prompt specifies the routing labels. A follow-up prompt describes the required replacement or proposal format for that platform. See [Swift requests](Apple/Mac/Agents.swift) and [C++ requests](Desktop/Offers.hpp) for the exact contract.

## Verify a build

The [desktop workflow](.github/workflows/desktop.yml) defines native checks for all three systems. The Windows and Linux guides include commands to run them locally. To test on Mac, build the app first and run the following in a graphical session.

```sh
Scripts/test.sh core
Scripts/test.sh app ".build/One Public.app"
Scripts/test.sh visual ".build/One Public.app" "$(mktemp -d)"
```

The core tests exchange draft histories between Swift and C++ and check conflicting edits. The app tests use a disposable copy to exercise failed builds, activation and rollback. Visual checks use synthetic documents and do not send mail.
