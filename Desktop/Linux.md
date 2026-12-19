# One Public on Linux

One Public draws and edits text directly with X11 and Xft. Writing, saving, search and word counts work offline.

A compiler with C++17 support, pkg-config and the system X11 and Xft development headers are required. On Debian the packages are `g++`, `pkg-config`, `libx11-dev` and `libxft-dev`.

The Debian 13 x86-64 build needs an X11 or XWayland display, installed fonts, X11, Xft, glibc 2.38 or newer and a C++ runtime providing `GLIBCXX_3.4.32`. On older systems, build from source against the local libraries.

Build and run from the project root.

```sh
mkdir -p .build
Desktop/build-linux.sh .build/OnePublic
.build/OnePublic
```

Choose **New** or start typing. **Load** opens recent drafts. Drag the top strip to move the window or the lower right corner to resize it. Move the pointer to bring the controls back.

| Action | Key or gesture |
| --- | --- |
| New blank draft | Ctrl+N |
| Capture the X11 primary selection in a new draft | Ctrl+B |
| Open or focus the second window | Ctrl+2 |
| Save and browse recent writing | Ctrl+L |
| Save and close the window | Ctrl+W |
| Save all windows and quit | Ctrl+Q |
| Save immediately | Ctrl+S |
| Import a local text file | Ctrl+O |
| Export plain text | Ctrl+E |
| Undo or redo | Ctrl+Z or Ctrl+Shift+Z |
| Select everything without copying | Ctrl+A |
| Place the cursor or select a range | Click once or drag |
| Select and copy a word, line, paragraph or everything | Click 2, 3, 4 or 5 times |
| Open X and WhatsApp previews | Share or Ctrl+P |
| Switch preview and copy selected text | Tab, then Ctrl+C |
| Open the prompt | Ridge Mark, Ctrl+K or Ctrl+J |
| Review a reply | Ctrl+R |
| Return to writing | Esc |

A third new draft reuses the second window after saving. Load shows the last 30 days. Search includes older writing, related English and Finnish terms and literal matches. Reopening a draft restores up to 128 previous revisions for undo, subject to a memory limit. Saved versions stay on disk. A cleared note keeps its old title. Untouched drafts have no saved record.

## Storage and settings

Local files live under `$XDG_DATA_HOME/OnePublic/Revisions` or `~/.local/share/OnePublic/Revisions`. They contain readable text, including previous versions. Keep this folder private. The editor saves locally while editing and before leaving a note. A save error keeps the window open.

Sync, the global shortcut and external assistance are off by default. Set options before starting the editor. A second launch contacts the running One Public process. Use Ctrl+Q to quit before changing settings.

* Set `ONE_PUBLIC_SYNC_DIR` to the absolute path of a dedicated **Revisions directory** in a trusted sync folder, for example `$HOME/Sync/OnePublic/Revisions`. Use the same exchanged folder on each device. One Public exchanges versions on launch, every 15 seconds and on normal exit. Simultaneous changes can create separate entries. Reopen through Load to see incoming edits. Your folder service handles transport.
* Set `ONE_PUBLIC_GLOBAL_SHORTCUT=1` to request Ctrl+B across X11 applications. If successful, One Public stays active after the last window closes and replaces the normal Bold shortcut. Capture leaves the clipboard alone. An application may expose an earlier selection or none at all. On XWayland, selections and global shortcuts may only work between X11 windows.

## Text and sharing

Drop local UTF-8 files or plain text on the opening screen or into a draft. Multiple files keep the supplied order. Imports accept up to 16 MiB and normalize line endings. Use regular files, without symbolic links. The import and export prompts start in Documents if it exists. Export adds `.txt` to names without an extension and refuses existing paths. For transfers too large for the X11 clipboard, use import or export.

X adds spacing between adjacent nonempty lines. Its count uses Unicode code points and may differ from the service's count. WhatsApp wraps the original in triple backticks. The preview is selectable. Neither action posts or sends anything.

## Optional assistance

Press Ctrl+K, type **word count** and press Ctrl+Enter. This works locally on the selection or, if nothing is selected, the whole draft.

AI features require a connection to a model. Choose a [compatible helper](../README.md#optional-assistant) for your local or hosted model. A hosted model needs internet access.

Set `ONE_PUBLIC_ASSISTANT` to the absolute path of a trusted executable. **The program runs with your account permissions and may transmit or store your text.** It starts only when you submit a request. The first call includes your request and whether a draft and selection are present. The helper's classification determines whether a second call includes the full draft and selected text or optional app source.

App requests omit the draft. To share source for these requests, set `ONE_PUBLIC_SOURCE` to the absolute project root or Desktop directory. The editor reads only `Linux.cpp`, `LinuxAgent.hpp`, `Offers.hpp`, `One.cpp` and `One.hpp` from that folder. Review those files before enabling this option.

Each call runs the configured executable directly, with no arguments, in `/`. It receives only `HOME`, `PATH=/usr/bin:/bin` and `LANG=C.UTF-8` in its environment. It reads one JSON line on standard input and writes a JSON event stream on standard output. Return one successful result and exit with code zero. Each call has a five-minute timeout and a 16 MiB file size limit. See [Offers.hpp](Offers.hpp) for the request format and routing labels.

```json
{"event":"user","message":{"content":"..."}}
```

```json
{"event":"result","result":{"status":"SUCCESS","response":"REPLY Example answer"}}
```

Ctrl+R opens the reply. Apply or Ctrl+Enter imports a writing suggestion only when the original draft still matches. Ctrl+Z undoes that replacement. Answers, app proposals and stale writing replies are copy-only. Closing or replacing a draft discards its pending result. It cannot retract text already delivered.

## Checks and limitations

Run the headless editor checks from the project root. They use a temporary library, fixed-width text measurements and a simulated helper.

```sh
mkdir -p .build
c++ -std=c++17 -Wall -Wextra -Wpedantic Tests/Linux.cpp Desktop/One.cpp \
    $(pkg-config --cflags --libs x11 xft) -o .build/linux-test
.build/linux-test
```

These checks do not exercise a live display. Verify window management, keyboard entry, clipboard, file drops and selection capture on the target desktop. Verify sync with two test profiles before relying on your folder service.

The editor moves by Unicode code point. Complex script shaping, multi-code-point emoji and right-to-left layouts have limited support. This edition does not install proposed changes, convert media, provide dictation, create images or PDFs, send mail or sync settings.
