# One Public on Windows

One Public is a native plain text editor for Windows 10 version 1703 or later. It uses the Windows Rich Edit control. Writing, search, history, sharing previews and common word counts work offline without an account. Folder sync, global selection capture and external assistance are off by default.

## Build

From the repository root in a Visual Studio Developer Command Prompt with the C++ desktop tools and Windows development kit, run `Desktop\build-windows.cmd`. Choose the x64 or Arm64 prompt for your target. Run `Desktop\.build\OnePublic.exe` to open the editor.

To cross-compile from the project root using LLVM MinGW, put its bin directory on the path and run these commands.

```sh
Desktop/build-windows.sh OnePublic-x86_64.exe
CXX=aarch64-w64-mingw32-clang++ Desktop/build-windows.sh OnePublic-aarch64.exe
```

When distributing cross-built executables, include the notices supplied with the toolchain. LLVM MinGW provides `LICENSE.TXT` at its root and `COPYING*` under `<target>/share/mingw32`, including `COPYING.MinGW-w64-runtime.txt`.

## Write

- Choose **New** or press Ctrl+N for a blank page. Ctrl+2 opens the second window. Another new request saves and reuses the second window while protecting the first.
- Inside One Public, Ctrl+B starts a draft with the selection. To enable it in other apps, set `ONE_PUBLIC_GLOBAL_SHORTCUT=1` before launch. This takes over Ctrl+B across Windows while the editor runs. It requests selected text through Windows accessibility and leaves the clipboard alone. An app may deny access, lack selection support or take longer than 350 milliseconds. In that case the draft opens empty. Captured text saves like any other draft.
- Click once to place the cursor. Click two, three, four or five times to select and copy a word, displayed line, paragraph or entire draft. Ctrl+A selects without copying. Drag normally to select text.
- Ctrl+L saves and opens **Load**. The first list covers the last 30 days. Type to search all notes by title, text and related English or Finnish terms. Double-click a result or use the arrow keys and Enter. Escape returns to the start.
- Ctrl+Z uses ordinary undo. Reopening rebuilds up to 79 prior saved changes within a size budget. Ctrl+H shows the full saved history. Double-click a version to restore it as another change, or press Escape to return.
- Ctrl+O imports UTF-8 text files in the order Windows supplies. Dropping files onto the start screen creates a draft. In a draft, importing inserts at the caret or replaces the selection. Ctrl+E exports plain UTF-8 text with a suggested filename ending in `.txt`. The editor accepts up to 16,777,216 UTF-16 code units.
- One Public saves after half a second of inactivity, on losing focus and before closing or switching notes. Ctrl+S saves immediately and requests sync. Ctrl+W saves and closes. A failed local save keeps the window open. Closing the final window exits One Public and releases the shortcut.

## Share and ask

**Share** (Ctrl+P) opens a selectable X preview with extra space between adjoining nonempty lines. The count measures Unicode code points, so the platform's weighted count may differ. Choose WhatsApp to wrap the original in three backticks on each side. Select part of a preview and press Ctrl+C or choose Copy all. These actions leave the draft alone and never publish or send the text.

**Ask** (Ctrl+K, Ctrl+J or Ctrl+R) opens the prompt. Try “word count” for a local count of the selection or the full draft. Questions give a selectable response. Only writing edits can offer a replacement. Review the suggestion before replacing the selection or draft. You can keep editing while waiting. A changed draft blocks application, and Ctrl+Z reverses an accepted change.

## Optional assistant

AI features require a connection to a model. Choose a [compatible helper](../README.md#optional-assistant) for your local or hosted model. A hosted model needs internet access.

Set `ONE_PUBLIC_ASSISTANT` to the absolute path of a trusted helper executable ending in `.exe`. Omit quotes and arguments from its value. Restart One Public after changing settings. The editor runs that exact program directly with no shell or extra arguments. It sends one line of UTF-8 JSON on standard input and reads result events from standard output. The helper runs with your permissions and inherits your environment. It may send or retain information externally. Closing Ask cancels the local process and cannot retract data already delivered.

The first request includes the prompt and whether a draft and selection are present. A helper can then request writing context, including the **entire draft** and selected text, or app context. For app questions the editor omits the draft. To include Windows source, set `ONE_PUBLIC_SOURCE` to an absolute path to this project root. Only six files in `Desktop` are eligible. They are `Windows.cpp`, `WindowsTools.hpp`, `Windows.rc`, `One.cpp`, `One.hpp` and `Offers.hpp`. The editor displays proposed patches for review. It never builds, runs or installs them.

## Storage and privacy

Local revisions live under `%LOCALAPPDATA%\OnePublic\Revisions`. To exchange revisions, set `ONE_PUBLIC_SYNC_DIR` to the absolute path of a dedicated, private revisions folder. Leave it unset for local storage only. The files contain readable text including older versions. The folder provider handles any transfer between devices.

One Public checks for changes on startup, about every 30 seconds when local edits have been saved, on Ctrl+S, on Load and on exit. Folder access is synchronous, so a stalled provider can delay interaction. Load again to see incoming changes. Concurrent edits can become separate notes. A cleared saved note retains its history. Empty drafts that were never written have no file to prune.

## Native checks

Build and run the smoke test in a Developer Command Prompt on Windows.

```bat
Desktop\build-windows.cmd --test
Desktop\.build\WindowsTests.exe
```

To cross-compile the test with LLVM MinGW, add `--test` before the output filename in either cross-build command and use a separate name such as `WindowsTests-x86_64.exe`. Run the resulting file on Windows. The test uses temporary synthetic text and a copy of its own process as a helper. It checks settings, text encoding, export collisions, source filtering, local counting, stale edits, pre-launch cancellation and a two-way pipe transfer. It never runs a configured assistant or opens the normal library.

For a separate desktop check, use a temporary Windows profile and synthetic text on each architecture.

1. With default settings, verify Ctrl+B in another app remains available. Enable the global shortcut and restart. Copy a marker, select different text in another app and use Ctrl+B. Verify the marker still pastes. Repeat in a password field and confirm no protected text arrives.
2. Check each click count on a wrapped paragraph with Finnish letters and emoji. Check normal dragging, Ctrl+A, keyboard entry and display scaling.
3. Create three drafts, verify only the second window is reused and reload all three. Clear one, close and reopen, then test undo and History. Simulate a local write failure and check that closing leaves the draft visible.
4. Import multiple text files, export under a custom name and compare the words including non-ASCII characters. Check that an unsupported binary file leaves the editor intact.
5. Connect two isolated profiles to one test folder. Edit the same note offline on both, reconnect and check both branches and their histories. Repeat with an unavailable folder.
6. Check both share previews, selection and copy. With a trusted offline test helper and synthetic data, check missing helper behavior, successful replies, cancellation, stale replies and undo after Apply. Confirm that Ask includes only the allowed files when explicitly configured.

The Windows edition does not include image and media transcription, Word or PDF conversion, image, mail or PDF previews, automatic installation of software changes or personal settings sync.
