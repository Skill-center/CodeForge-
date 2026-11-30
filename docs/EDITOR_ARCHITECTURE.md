# Editor Architecture

**Status:** Phase 2 built (W1–W7) and accepted by the owner on 2026-11-10 ([PHASE_2_REPORT.md](phases/PHASE_2_REPORT.md)); Phase 3 added the explorer's operations, Go to File and outside changes (§6), and Phase 5 W6 the composition (§2). **The engine is CodeMirror 6** (ADR-0004 Accepted 2026-11-06, after the W3 benchmark on the emulator and the owner's low-end phone). §6–§10 describe the editor as built.

---

## 1. Engine decision: CodeMirror 6 (decided in W3; Monaco challenged and measured)

Spec §3 requires evaluating Monaco first, then choosing on **actual Android device testing**. Desk evaluation (2026-11-05):

| Criterion | Monaco 0.57.0 | CodeMirror 6.43.x |
|---|---|---|
| Mobile browser support | **Upstream README: not supported** (mobile browsers/mobile web frameworks) | Built around native selection/editing; mobile + IME a design goal |
| Bundle (core+1 language) | multi-MB; full published build ~24 MB pre-shake | ~400 KB min / ~135 KB gz; minimal ~75 KB gz |
| Touch/IME architecture | custom hidden textarea hacks tuned for desktop | contentEditable/native-selection based; Android IME behaves like a text field |
| Workers | language services need worker plumbing in WebView | Lezer parsers run in-process, incremental |
| VS Code feature parity | closest (it IS the VS Code editor) | needs assembly: completion/hover/diagnostics wired to our LSP client |
| Accessibility | paging screen-reader mode | first-class a11y goal |
| License | MIT | MIT |

Sources: Monaco README/upstream docs; 2026 comparisons ([pistack](https://www.pistack.xyz/posts/2026-08-22-browser-code-editors-monaco-codemirror-ace-comparison/), [portalzine](https://portalzine.de/javascript-code-editors-that-transform-textareas-a-comprehensive-comparison/)). Desk verdict: **CM6 is the only credible mobile-first candidate**; Monaco's mobile-unsupported status is disqualifying unless the device gate surprises us.

### The gate (Phase 2, before editor workstream 2)

Both engines built with identical scope (JS/TS/Python/JSON/HTML/CSS highlighting, completion UI stub, find/replace). Measured on a mid-range arm64 device + low-memory device:

| Metric | Budget (pass/fail) |
|---|---|
| Cold bundle load → first paint | ≤ 800 ms mid-range |
| Keystroke → glyph latency (p95, 60 keys) | ≤ 32 ms |
| IME correctness suite (Gboard: composing, autocorrect, swipe, CJK, emoji) | 0 corruption/lost-char events |
| 1 MB file open + scroll | no OOM; scroll jank < 5% frames > 32 ms |
| WebView RSS after 10 min editing | ≤ 250 MB |
| Bundle size (gz, shipped) | ≤ 1.5 MB |
| Selection handles, copy/paste, undo/redo | all pass manual matrix ([PHASE_2_SELECTION_MATRIX.md](phases/PHASE_2_SELECTION_MATRIX.md)) |

CM6 must pass all; Monaco is given the same suite for the record. Result + raw numbers recorded in `docs/phases/PHASE_2_REPORT.md`; ADR-0004 flips to Accepted with the winner. **If CM6 fails the IME suite, we stop and reassess (custom Flutter editor fallback study) rather than ship a corrupting editor.**

### As built in W3: how the gate measures

Both benchmark pages come from `editor/bench/` (`npm run build:bench`). They are built with the same page kit as the editor page (`editor/tool/page_kit.mjs`: one self-contained document, a hash-pinned CSP, the licence gate and the notices) into `app/assets/editor_bench/`. That directory is gitignored and is built only for the phase gate and the phone APK. Monaco 0.57.0 is a dev dependency, never part of the shipped editor page. It runs without web workers, through its own in-process fallback, and with a small hand-written JSON Monarch grammar, because 0.57 ships none.

| Metric | How it is measured | By |
|---|---|---|
| Cold load | navigation start → the first frame painted after the editor is mounted | the page (`bench/harness.ts`) |
| Typing (engine path) | 60 characters through the engine's own typing path, each timed to the end of the next frame | the page |
| Input → frame | 60 keys sent as DevTools `Input.insertText`, each timed from its first input event to the end of the next frame (`bench/input_recorder.ts`) | DevTools driver |
| Composition | 9 cases sent with `Input.imeSetComposition` / `Input.insertText`, each document compared with the expected text: Latin predictive, autocorrect replacement, pinyin, Japanese, Hangul, emoji, cancelled composition, mid-line and backspace inside a composition | DevTools driver |
| 1 MiB file | open time, typing p95 in the middle of the file, and the share of frames over 32 ms during 3 s of scripted scrolling | the page |
| Memory | total PSS of the app process plus its WebView renderer processes (`dumpsys meminfo`) after the scripted session, which takes minutes rather than the ADR's 10 | DevTools driver |
| Size | gzip size of the self-contained page | the build manifest |

- **In the phase gate:** `app/integration_test/editor_bench_test.dart` drives Settings → Developer → Editor benchmark on the debug APK. It runs 3 fresh WebViews per engine in ABBA order and reports medians. It then hands each engine's page to `editor/tool/bench_cdp.mjs`, which reaches the WebView's DevTools socket over adb. `editor/tool/bench_report.mjs` merges both into `app/ci-results/gate/editor_bench.json` and `.txt`, with every value checked against its budget. A budget miss is evidence for the decision, not a gate failure; the gate fails only when a run cannot complete.
- **What the emulator can show:** the CI emulator composites the WebView in software (swiftshader) and runs a debug APK. Its first gate run (42206498197) reached about 7 fps for both engines while scrolling. Its frame-timed numbers (typing, input, scrolling) and its memory therefore compare the engines but don't test the absolute budgets; those need hardware. Cold load, composition correctness and size are meaningful on the emulator as they are.
- **On a phone:** the same screen runs the in-page suite and an on-screen typing check per engine through the real keyboard: the document is compared with the expected phrase, and keyboard input → frame latency is recorded. The profile arm64 APK from the phase gate carries the pages; steps are in `docs/phases/PHASE_2_PHONE_CHECKLIST.md`. A profile build has no DevTools socket, so the phone provides no driver numbers (DevTools input latency, composition cases, memory).

## 2. Integration topology

```
Flutter (Dart)                      WebView (bundled assets only)
┌──────────────────────┐   JS bridge ┌─────────────────────────────┐
│ DocumentController   │◄───────────►│ protocol.ts (validated)     │
│  tabs, dirty, saves  │  messages   │ CM6 EditorState per doc     │
│ EditorHost: shadows  │             │ one EditorView, swapped     │
│  journal (W5)        │             │ mobile extensions:          │
│  LspFeatures (Ph. 6) │             │  symbol toolbar hooks,      │
└──────────┬───────────┘             │  indent/fold/brackets,      │
           │ Dart calls              │  search panel, completions  │
┌──────────▼───────────┐             └─────────────────────────────┘
│ FileService          │  projects: dart:io, atomic writes (W4);
│  dart:io | SAF broker│  folders: the Kotlin broker (Phase 3)
└──────────────────────┘
```

- **Composition (since Phase 5 W6, the owner's decision):** the manifest's `io.flutter.embedding.android.EnableHcpp` has the engine compose every platform view, this WebView included, with Hybrid Composition++ on Android 14 and later with Impeller on Vulkan: the WebView sits in Android's view hierarchy and SurfaceControl composes it with Flutter's frame, so it is not copied into a texture. Elsewhere, the emulator included, it keeps Flutter's texture layer. On Test Lab's Pixel 8a the app before any terminal took 32.5 MB less with it, the editor's WebView no longer copied (TERMINAL_ARCHITECTURE §2.2). Taps and the keyboard through it are on the Phase 5 phone checklist, since no automated test reaches it with a real keyboard.
- **One WebView, many documents.** CM6 `EditorState` per open tab; switching tabs swaps state into the single `EditorView` (cheap, keeps scroll/undo per state). Avoids N WebViews (memory, R6).
- **Dart owns truth for persistence; CM6 owns truth for live editing.** On open: Dart reads the file through `FileService` (strict UTF-8; the byte-order mark and line-ending style are noted and stripped) → `doc.open(id, text, language)`. While editing: CM6 applies changes locally at 60 fps and emits **change sets** (CM6 `ChangeDesc` JSON: retain/insert/delete spans), debounced ~150 ms and flushed on blur, save and tab switch. Dart applies them to its shadow buffer, and the W5 journal makes them crash-safe (§7). On save: Dart takes a snapshot (which flushes pending changes), encodes it in the file's own format and writes it atomically (temp file, flush, rename). A file changed outside the app since it was read is caught at save time by its stamp, and the user decides whether to overwrite. Since Phase 3 W5 a change made while the file is open is also taken in as it happens: a document without unsaved changes reloads through a guarded `doc.replace`, and one with unsaved changes keeps them while the user picks. Details: §6, *Outside changes*.
- **No full-document sync per keystroke** (spec §6.3). Full text moves only on open, save-conflict resolution, and recovery.
- **Protocol v1** (`editor/src/protocol/` ↔ `app/lib/core/editor/protocol.dart`): envelope `{v: 1, id, type, payload}`, strict on both sides (unknown type, version or field → rejected and logged). Host → editor: `editor.configure`, `doc.open/activate/close/replace/flush/snapshot/setLanguage`, `cmd.insert/exec/gotoLine`, `search.set`. A snapshot answers with the text, version and main selection, plus `scrollTop` for the active document (the only one with a laid-out view). Editor → host: `editor.ready`, `doc.changed`, `doc.viewState`, `editor.history`, `editor.focus`, `ime.composition`, `app.shortcut`, `search.state`, `editor.log`, and `response` (correlated by id, with timeouts). Contract tests: the same JSON fixtures (`editor/test/fixtures/`) run in vitest and in `app/test/core/editor_protocol_test.dart`. Later work adds types, each with fixtures on both sides: W4 added `doc.setLanguage` (Save As to a new extension re-highlights the same document), and W6 the `search.state` event (§8). Phase 3 W5 gave `doc.replace` an optional `baseVersion` and the error code `stale`: the page refuses a replace whose document has moved past that version or holds edits it has not sent yet, so reloading a file that changed outside the app never replaces typing. Phase 6 W5 added the language features: `diag.set` and `doc.applyEdits` from the host, the page's requests `lsp.complete`, `lsp.resolve`, `lsp.hover`, `lsp.definition` and `lsp.prepareRename` (each answered once through `response`, whose result both sides check against the request) and `lsp.cancel`, the error codes `unavailable`, `timeout`, `cancelled` and `server_error`, and the commands `goToDefinition`, `renameSymbol`, `showHover`, `startCompletion` and `acceptCompletion` (LSP_ARCHITECTURE §2). The page's part is `editor/src/editor/lsp.ts`: completion, the lint layer, the long-press symbol menu, F12, F2 and F8. Phase 6 W6 added `probe.read` from the host: the page's completion timings (`editor/src/editor/timings.ts`, each list from its request to the frame that drew it), which the language gate's phone test reads. Phase 8 W3 added `editor.contributions`, the whole of what the installed extensions add to the editor, and an optional `contributedLanguage` beside the language on `doc.open` and `doc.setLanguage` (§12).
- **Host and recovery** (`app/lib/application/editor/editor_host.dart`): the host keeps a shadow copy of every open document and applies each `doc.changed` to it only if it follows on exactly (base version, lengths); anything else is refused and the shadow is rebuilt from a snapshot. Whenever the page announces `editor.ready` (first start, reload, restart), the host replays the configuration and reopens every document from its shadow, selection and scroll included. The host reports ready as soon as the page announces itself, before that replay finishes. Commands that need the page to hold the document therefore wait for a replay in flight: `doc.activate`, `doc.snapshot`, `doc.flush` (and so `doc.replace`), `doc.setLanguage`, `cmd.insert` and `cmd.exec`. With no replay in flight they go out at once, in call order. A delayed `doc.activate` is dropped when another document was activated meanwhile. `doc.open` and `editor.configure` never wait, because the replay is built to run alongside them. Until W5's gate caught it (run 42379885027), a command in that window reached a page with no active document. A WebView renderer crash cannot be caught (the plugin exposes no `onRenderProcessGone`), so it ends the app process, and unsaved text comes back from the hot-exit journal (§7).

## 3. Mobile editing experience (spec §4.4)

- **Symbol toolbar** (Flutter widget above IME): customizable row — `Tab ⇥ {} [] () ; : = > < " ' | & $ # ~ \` _ /` + undo/redo + cursor arrows + dismiss-keyboard. Long-press for paired variants. Config per language; hardware keyboard attached → toolbar collapses to a slim strip. *As built (W6, §9): the toolbar is hidden outright while a hardware keyboard is attached and the soft keyboard is down, and comes back whenever the soft keyboard is up.*
- **Selection visibility:** the active line is highlighted only around a plain cursor, never while text on it is selected (`editor/src/editor/active_line.ts`). The host sends the active-line colour as an opaque, contrast-tested token, and CodeMirror draws selections beneath the lines, so a highlighted line would hide its own selection. The phone run in W3 found exactly that.
- **IME integration:** CM6 runs in contentEditable mode; Flutter side uses `SystemChannels.textInput` awareness only for toolbar insets — the WebView owns its IME session (no double-IME). Tested matrix: Gboard swipe, voice, CJK, RTL, emoji, physical keyboard.
- **Shortcuts (hardware):** editing keys (Ctrl+Z/Y/Shift+Z, Ctrl+/, Ctrl+D, Alt+↑/↓, F3) are CM6 keymap. Ctrl+F, Ctrl+H and Ctrl+G open the app's find bar and go-to-line dialog, so they are app shortcuts (§8). App-level shortcuts work wherever the keyboard focus is: §6 "Shortcuts".
- **Tabs & dirty state:** Flutter tab strip (scrollable, close buttons, dirty dot), with state in `DocumentController` (§6 "Documents and tabs"). Tabs reopen after a restart from W4. Unsaved text survives process death from W5's journal (Phase 2 acceptance: kill mid-edit → reopen → zero loss).

## 4. WebView hardening (summary; full: SECURITY.md)

As built in W1–W2: one self-contained page, loaded with `loadHtmlString` under `https://appassets.androidplatform.net/`. `WebViewAssetLoader` is unreachable, because the plugin exposes no request interception. The CSP is `default-src 'none'; script-src 'sha256-<build hash>'; style-src 'unsafe-inline'; font-src data:; base-uri 'none'; form-action 'none'`. File and content access are off, geolocation is off, and every navigation is refused. The bridge is one JavaScript channel taking a JSON string, which is schema-validated, size-capped and rate-limited. Nothing remote is evaluated, and the page's SHA-256 is checked against its manifest before it loads. The W3 benchmark pages follow the same rules: they are verified the same way and hardened the same way.

## 5. Fallback posture

If WebView editing proves unreliable on target devices after the gate, the documented fallback is a **native Flutter editor surface** (custom render of a rope/text-buffer with CM6-like keymaps) — a major investment, deliberately out of scope unless the gate forces it. We do not silently degrade to a plain TextField and call it an IDE.

## 6. Files, documents and tabs (as built in Phase 2 W4 and Phase 3)

### Files

- **One app-private workspace in Phase 2.** `LocalFileService` (`app/lib/services/files/local_file_service.dart`) works in `<filesDir>/workspaces/demo`. MainActivity answers a single method, `filesDir`, on the `dev.codeforge/paths` channel; path_provider is not used (TECH_STACK.md §4). The first open writes the demo project into `<root>.seeding` and renames it into place, so a half-written demo never looks like a workspace.
- **Projects and folders since Phase 3** (ARCHITECTURE.md §2.8). Every project is a folder of its own in `<filesDir>/workspaces/<name>`, on `LocalFileService` as above. A folder from shared storage, picked in Android's folder picker, goes through `SafFileService` and the Kotlin storage broker (SECURITY.md §4.1), with the same codec, failures and size limit. Its paths are checked a second time in Kotlin, segment by segment, against the granted tree. **Its saves are not atomic:** a provider can't rename over a file, so the broker writes in place (mode `"wt"`) and reads the new stamp back. The document stays unsaved, with its text in the journal, until that has worked; a failed save says the file may be incomplete.
- **Paths are checked twice.** They are workspace-relative and `/`-separated. First as text (`app/lib/core/files/workspace_path.dart`): absolute paths, `.` and `..`, empty segments, control characters, the characters `\ : * ? " < > |` (other systems' separators, and what FAT-formatted storage cannot hold), over-long names and paths, and the save temp suffix are refused with a sentence the UI shows. Then on disk: the deepest existing ancestor, with symbolic links resolved, must lie inside the canonical (symlink-free) root. A link that stays inside works; a link that points out is refused (`outsideWorkspace`). Listings skip links and save temp files.
- **Reading.** Files up to 10 MiB; larger ones are refused (`tooLarge`) before anything is read, with both sizes in the message (§10). The file is stat'ed before and after reading, and read again if it changed meanwhile, so the stamp always matches the bytes. The codec (`app/lib/core/files/text_codec.dart`) decodes strict UTF-8. A byte-order mark is removed and remembered. Line breaks become `\n` for the editor and the file's style is remembered: CRLF when CRLF and lone CR breaks are the majority. Files that mix styles are flagged, and their line-ending chip turns amber; saving writes one style throughout. UTF-16/32 byte-order marks, NUL bytes and malformed UTF-8 are refused as `notText` with a reason; nothing is converted.
- **Writing is atomic.** The text is encoded in the remembered format and written to `.<name>.cf-tmp` beside the target, then flushed, closed and renamed over the target. A failure at any step deletes the temp file and leaves the target as it was; `test/services/local_file_service_test.dart` interrupts a save just before the rename to prove it. The data reaches the device before the rename, and the rename replaces the file in one step, so after a crash the file is the old version or the new one, never a mix of the two.
- **Conflicts are caught at save time.** Each document keeps the stamp (modified time and size) it was read or last saved with. A save passes it on, and if the file changed since, the save stops with `changedOnDisk`; the workbench asks before overwriting. Since Phase 3 W5 an outside change is also noticed when it happens (*Outside changes*, below).
- **Failures are typed.** Every operation returns a `FileFailure` with a `FileProblem` (`notFound`, `exists`, `wrongType`, `invalidPath`, `outsideWorkspace`, `notText`, `tooLarge`, `changedOnDisk`, `inUse`, `io`) and a message written for the user.

### Documents and tabs

- **`DocumentController`** (`app/lib/application/documents/document_controller.dart`) holds one `OpenDocument` per tab, keyed by path: its editor document id, language, file format, last saved text and stamp. The live text is the editor host's shadow, kept current from the page's change sets. *Dirty* means the shadow differs from the saved text, recomputed on every change (lengths first), so undoing back to the saved text clears the dot.
- **Save** takes a snapshot, which flushes pending edits, writes it, and records it as the saved text. Typing that lands while the file is being written is not on disk, so the tab stays dirty. Saves of one file run one at a time, in the order they were asked for.
- **Save As** writes the snapshot to the new path, creating the file unless the user confirmed replacing it, and then moves the tab. The editor document id stays the same, so the page keeps its cursor, scroll and undo history. The language is detected again from the new name and sent with `doc.setLanguage`. The original file stays as it was. A path that is open in another tab is refused (`inUse`).
- **New File** creates an empty file, refusing an existing path, and opens it.
- **Close** never asks by itself: the workbench (`app/lib/features/workbench/file_actions.dart`) first offers Save / Don't Save / Cancel for a tab with unsaved changes. The active tab falls back to the most recently used other tab. *Close others* asks about each unsaved tab, showing it while it asks, and Cancel stops there.
- **Language detection** goes by extension, then by whole file name (`.babelrc`, `.eslintrc`, `*.webmanifest`), then by the shebang of a file without a known extension (`node`, `deno`, `bun`, `ts-node`, `python3.x`, `pypy`; `env -S` and `NAME=value` are skipped). An explicit `.txt` stays plain text.
- **Restore.** The tab order and the active tab are part of the shell state (`codeforge.shell.v1`, debounced and flushed on pause). On start, the workbench opens the workspace and reopens those tabs, once per app run. Files that have gone are skipped, and with nothing to reopen, `main.js` opens. *Since W5, tabs (with their cursor and scroll) and unsaved text live in the app database; see §7.*
- **The tab strip** builds every tab and scrolls the active one into view, moving only as far as needed. The status strip shows the active document's language, its line endings (amber when mixed) and BOM.

### Shortcuts

App shortcuts work wherever the keyboard focus is. While Flutter has focus, the workbench binds them with `CallbackShortcuts`. While the editor page has focus, hardware keys never reach Flutter, so the page's keymap forwards them as `app.shortcut`, after flushing pending edits. Both paths, and the palette's commands, become one `WorkbenchIntent` (`app/lib/application/workbench_intents.dart`), which the workbench carries out because only it can show dialogs.

| Keys | Intent |
|---|---|
| Ctrl+S | Save |
| Ctrl+Shift+S | Save As |
| Ctrl+N | New File |
| Ctrl+W | Close tab (asks if unsaved) |
| Ctrl+Tab / Ctrl+Shift+Tab | Next / previous tab, wrapping |
| Ctrl+Shift+P (F1 in the page) | Command palette |
| Ctrl+F / Ctrl+H | Find / replace (§8) |
| Ctrl+G | Go to line (§8) |
| Ctrl+P | Go to File (Phase 3 W4) |

### Explorer operations (Phase 3 W4)

- **The file service** gains `createFolder`, `rename`, `move`, `copy` and `delete`, in both backends (`LocalFileService`, and `SafFileService` through the storage broker) and in the tests' `memory_file_service.dart`. None of them replaces anything: a taken name fails with `exists`, and the explorer asks for another. Every listed entry carries `FileCapabilities`. In a folder from shared storage they come from the provider's `DocumentsContract` flags, and a folder granted for reading only offers none; the explorer's menu offers only what they allow.
- **`FileOperations`** (`app/lib/application/file_operations.dart`) runs each operation through the file service, then brings the open documents, the explorer's view and listings, and Go to File's index up to date.
- **Rename and move keep the document.** `DocumentController.pathMoved` re-keys the tab, and the editor document id stays, so the page keeps the text, the cursor and the undo history. A new extension changes the language through `doc.setLanguage`. `SessionStore.movePaths` moves the tab and journal rows in one SQL transaction (prefix lengths counted in runes), so a process death right after a rename brings the unsaved text back under the new name. A rename or move onto the place of a tab kept for a file deleted with unsaved text is refused (`occupant`), and saves and opens in progress under the path finish first (`settle`), so none writes the old path again.
- **Delete.** Tabs of clean documents in the deleted file or folder close. Tabs with unsaved text stay, marked `deletedOnDisk`: a notice over the editor says the file was deleted and the text is still there, the tab's name is struck through, and TalkBack reads "deleted on disk". Their journal stays, without a base, so a restart brings the text back. Save writes the file again, creating missing folders. Deletes in a folder from shared storage are permanent, and the question says so.
- **Duplicate** names the copy `x copy.ext`, then `x copy 2.ext`, comparing names without case. **Copy Path** copies the workspace-relative path. Copies in a project keep the permission bits, skip links, stop at 10,000 items or 64 levels, and leave nothing behind when they fail.

### Go to File (Phase 3 W4)

- **Opening it:** Ctrl+P, which the editor page forwards as `app.shortcut` `goToFile`, or *Go to File…* in the command palette. The pick opens in the editor; a file that has gone since the index found it is reported and leaves the index.
- **The index** (`app/lib/application/file_index.dart`) lists the workspace through the file service the first time Go to File opens there, top folders first, every listing awaited, so the UI never waits on it, and the dialog shows the files found so far. It never enters `.git` or `node_modules`, stops at 50,000 files and says so, and goes 64 folders deep. A folder that can't be listed is left out; only the top folder failing fails the index, and the next opening tries again. `FileOperations`, New File and Save As keep it current, applying one change at a time after any build; a move into or out of a skipped folder lists everything again. Switching workspaces drops it. Since W5, a watched folder that changed outside the app brings its part of the index in line (*Outside changes*, below); changes in folders nobody watches show once the workspace is opened again.
- **Matching** (`app/lib/core/files/fuzzy_match.dart`): the query's characters must appear in the path in order, case and spaces ignored. Matches score higher when their characters start a segment or a word (after `/`, `_`, `-`, `.`, a space, or at a lower-to-upper case change), run together, and lie in the file name rather than its folders, as fzf's first algorithm does: the shortest window holding the query, matched greedily. Equal scores put the shorter file name first, then the shorter path. Each path is prepared once per index (lower case, where its name starts), and typing more narrows the previous matches instead of searching again. Hidden files follow the explorer's setting.

### Outside changes (Phase 3 W5)

Another program (a formatter, git, a sync app, another editor) may change a file while it is open. The app watches what the user can see and takes changes in as they happen.

- **What is watched** (`app/lib/application/file_watch_controller.dart`): neither backend watches a whole tree, so folders are watched one by one: the workspace root, the folders of the open documents (the active one's first), then the expanded folders that show, shallowest first; 64 at most. `FileService.watchFolder` does the watching. In a project it uses inotify through `Directory.watch`, one folder each (Dart has no recursive watch on Linux, Android included). In a folder from shared storage the broker keeps the folder's children query open with a `ContentObserver` on its cursor (`storage/FolderWatches.kt`): Android's file-system provider watches the folder with inotify for as long as such a cursor is open and notifies it. The notices reach Dart through Pigeon's `StorageEvents.folderChanged`, at most every 100 ms per folder. A provider that sends nothing costs one open cursor; the re-checks below cover it.
- **Gathered, then taken in.** Notices gather for 300 ms from the first, so a tool that rewrites many files lists each folder once. Each folder that changed is listed again: through the explorer's listings when it has one, so the tree shows the change, and into Go to File's index either way (`FileIndexController.folderListed`: files that appeared join, files and folders that went leave with everything in them, and new folders are walked). A folder that is gone leaves the listings, the index and the expanded folders. Then the open documents in the changed folders are compared with their files (`DocumentController.checkDisk`).
- **Re-checked anyway:** every open document when the app comes back to the foreground, the active one when a tab is activated, and all of them every 5 s while the app is in the foreground. `FileService.stat` answers a file's stamp as `readText` would report it, without reading it (a folder from shared storage whose provider gives no time hashes the bytes, as reading does). In the background nothing runs: notices wait. Coming back tries again the watches that failed, and compares the open documents while every watched folder is listed again, since notices may have been missed.
- **A clean document** whose file has a new stamp is read again. Text that is the same (a touch) only moves the stamp. New text reloads through `EditorHost.reloadText`: `doc.replace` with `baseVersion`, which the page refuses when anything was typed since (the version moved on, or edits wait in its 150 ms batch). The page keeps the cursor inside the new text and the active document's scroll; undo history starts over. A notice says the file was reloaded.
- **A document with unsaved changes** keeps them. The file becomes the saved text and its stamp the document's, and the document gets the conflict `changedWhileOpen`; so does a clean document whose reload the page refused. A banner over the editor (not a dialog: typing goes on) offers *Keep mine*, which settles it, and *Use the file*, which asks first, then replaces the text. A save before the user picks asks whether to overwrite. Unsaved changes that turn out to equal the new file just make the document clean.
- **A deleted file** closes its tab with a notice when it has no unsaved changes; edits the page has not sent yet are fetched first, so they count. A tab with unsaved changes stays, marked deleted on disk, as after a delete from the explorer. A file that can no longer be read (not text, too large) leaves the document as it is, and that stamp is not read again.
- **The app's own writes** cause notices like any other, and change nothing: a save records the stamp it wrote, a file that still has it is left alone, and documents being opened or saved are not looked at.
- **Evidence:** `app/test/application/file_watch_test.dart` (the watcher and `checkDisk`, in real time over an in-memory workspace whose outside changes notify their folder), `app/test/widget/outside_changes_test.dart` (the banner, the notices, the explorer, the background), the services' tests (`stat`, `watchFolder`, the Pigeon client's watch), and on the emulator the gate's `watch` group (`app/integration_test/watch_test.dart`), which times each reload from the write itself.

## 7. Zero-loss editing: the hot-exit journal (as built in W5)

Spec §4.4: never lose text, never corrupt a file, never jump the cursor. Saving stays the user's decision. The journal keeps the unsaved text safe in the meantime, so that killing the app or a crash of the editor's renderer loses nothing typed (gate G4). The storage side is in ARCHITECTURE.md §2.6 and the ADR-0008 amendment.

### What is written, and when

- **Change sets, as they arrive.** The page reports every edit as a CodeMirror change set with its base version, new version and the text length before and after (§2). The host applies it to its shadow and passes it on as `DocumentEdited(docId, version, change: JournalChange)`. If the edit makes the document dirty, `DocumentJournal` appends the change to its journal. Since Phase 6 W4 the language clients take the same events: each change set goes to the document's server as ranges (LSP_ARCHITECTURE §2).
- **A snapshot, from which the changes continue.** A snapshot is the document's full text at a known version. One is taken:
  - at the first unsaved edit;
  - when the user switches tabs (for the tab being left);
  - on pause, and on `checkpoint()`;
  - every 5 s while new changes arrive (documents over 512 KiB at most once a minute);
  - after 200 changes, so a replay stays short;
  - whenever a change does not continue the last one written: a version gap, or a whole-text replacement such as a resync after a refused change or "Use the file".

  Each snapshot replaces the document's stored changes in one transaction.
- **Gone when clean.** A document that becomes clean again loses its journal: saved, closed with "Don't save", or typed or undone back to its saved text. A save while typing continues rebases the journal onto the new saved text. Save As moves it to the new path.
- **Cursor and scroll.** The page reports `doc.viewState` after the cursor or scroll settles (`ViewStateChanged`). The controller saves the tabs at most once a second after such reports, and also when tabs open, close or switch, and on pause.
- **Failures.** Writes go through one queue, in order. A failed write marks every journal as needing a fresh snapshot, so later changes are never appended to a journal that is missing its base. The timer then retries without waiting for new edits. While writes fail, the editor shows a banner saying unsaved changes are not being backed up. It disappears after the next successful write.

### What a cold start does

`DocumentController.restoreTabs` loads the saved tabs. On the first W5 start it imports the shell envelope's tabs instead (ARCHITECTURE.md §2.6). It then adds any document that has a journal but no tab, and for each journal:

1. **Replays** the snapshot and its changes in order (`replayJournal` in `app/lib/core/editor/journal.dart`). Changes at or below the snapshot's version are skipped. Replay stops, keeping the text so far, at a version gap, a length that does not match, or a change set that does not apply. Damage after that point is dropped, never guessed at.
2. **Reads the file** and compares it with the replayed text and with the journal's `baseDigest`, the SHA-256 of the saved text the edits were made against. Since Phase 3 W6 the file's digest, like the journal's, is taken on a background isolate from 64 KiB (`digestText`), so a large file costs the UI no pause:
   - The replayed text equals the file: the journal goes and the document opens clean.
   - The file is the one the edits were made against: the document opens **dirty**, with the replayed text, cursor and scroll.
   - **The file changed meanwhile:** the document opens dirty with the user's text. The saved text is now the file's, and the conflict is `changedOnDisk`. The workbench shows the tab and asks: **Keep my changes** (they become unsaved changes to the file as it now is) or **Use the file** (the editor text becomes the file's and the journal goes). Closing the dialog keeps the user's text and asks again on the next start, so nothing is decided for the user.
   - **The file was deleted:** the same question, with "Discard changes" instead of "Use the file". Keeping the changes and saving creates the file again.
   - **The file cannot be read:** the document opens dirty, as `unreadable`.
3. **Rewrites the journal** as one snapshot of the replayed text, so the next start replays from there. Until the user answers, that snapshot keeps the old `baseDigest`, so an unanswered conflict is still a conflict after another restart.

The editor document is opened at the replayed version, with the saved selection and scroll. The page therefore continues the version sequence, and the next change appends to the journal without starting over.

### Renderer crashes and rotation

webview_flutter_android 4.14.1 does not expose `onRenderProcessGone`, so when the WebView renderer dies, Android ends the app too. The journal does not need a separate recovery path for that case: a renderer crash is a process death, and the next start restores as above. The emulator gate's edit pair checks exactly that (TESTING.md §1.2). It crashes the renderer of a running app that has unsaved text, then checks the text, the dirty dot and the cursor after relaunch. Rotation keeps the process: the manifest handles orientation and size changes, so Android does not recreate the activity. It also keeps the page. Rotating swaps the workbench's portrait layout for the docked one, and the editor pane moves across under one `GlobalKey` instead of being rebuilt. The page therefore keeps every document's undo history and does not reload. The edit pair checks that on the emulator: `edit_b` rotates to landscape and back, and the page must not restart. Until W5 the page reloaded on rotation, and the host restored text, cursor and scroll from its shadows. The journal is not involved.

## 8. Editing: find, replace and go to line (as built in W6)

Gate G5 asks for find and replace with regular expressions, undo and redo, and go to line, on top of what CodeMirror already does: highlighting, bracket matching, auto-close, auto-indent and folding (`editor/test/editing.test.ts`). The find bar is Flutter, styled like the rest of the workbench. The search itself runs in the page, next to the text.

### The search session

- **One session, in the page** (`editor/src/editor/search_session.ts`). The bar sends `search.set` with the query, the options (match case, whole word, regular expression) and the replacement, and the page answers whether the query is usable. The session follows the user: switching tabs applies it to the newly active document, and so does a document replaced by a resync. A document that is left loses its highlights.
- **Counts, reported.** The page posts `search.state {docId, open, valid, matches, current, capped}` after the query, the text or the selection changes, at most every 100 ms. It counts up to 1,000 matches (`MAX_COUNTED_MATCHES`); past that, `capped` is set and the bar says "1000+". `current` is the match the selection is on, counted from 1, or 0 when it is on none.
- **CodeMirror's commands, not its panel.** Stepping and replacing run CodeMirror's `findNext`, `findPrevious`, `replaceNext` and `replaceAll` against the session's query, and only while that query is valid. The page paints the matches itself: CodeMirror's highlighter paints only while its own search panel is open, and that panel would be a second, unstyled find UI. CodeMirror's search keymap is left out for the same reason, because Ctrl+F, or F3 with a broken query, would open the panel.
- **Replacing.** "Replace" on a match replaces it and selects the next one; anywhere else, it first selects the next match. "Replace all" is one undo step. With regular expressions, `$1`, `$&` and `$$` work as in CodeMirror. A read-only document refuses both.
- **Ending it.** The bar's close button and Escape in the bar run `closeSearch`. Escape in the editor ends the session in the page, which reports `open: false`, and the bar closes too. The query and options stay for next time.

### The find bar

`FindController` (`app/lib/application/editor/find_controller.dart`) holds what the bar shows, and `FindBar` (`app/lib/features/workbench/panels/find_bar.dart`) draws it.

- **Opening** (Ctrl+F, Ctrl+H for replace, or the palette's Edit commands) flushes pending edits first. A selection on one line of at most 200 characters becomes the query, escaped when the bar is in regular-expression mode. The keyboard goes to the query field, with its text selected.
- **Keys in the bar:** Enter and F3 go to the next match, Shift+Enter and Shift+F3 to the previous one, and Escape closes. Enter keeps the keyboard up.
- **Reports** count only when they are about the document in view. A report that the session closed is ignored while a newer query is on its way, so typing never closes the bar. When the page restarts (§7), an open bar sends its session again.
- **Layout.** Every control is a 48 dp target, the text fields included: they fill their rows, and the box drawn around each is inset. At 560 dp and wider, the match case, whole word and regular expression toggles sit beside the query; narrower, they get a row of their own. Each toggle is one TalkBack node that says whether it is on. In the editor pane, the find row comes first, then one 48 dp row of the editor, then the tab strip, then the bar's other rows; the options row gives way before the replace row. A pane too short even for the find row clips the bar instead of removing it, because removing it would take the focused field, and the keyboard with it, which would grow the pane and bring the bar straight back.
- **Closing** from the bar gives the editor the keyboard back only when the bar had it.

### Go to line

Ctrl+G, or Go to Line… in the palette, asks for a line (`app/lib/features/workbench/editor_dialogs.dart`). The dialog takes `42`, or a line and column as `42:7`, `42,7` or `42.7`. It opens the number keyboard, where `42.7` is the easy one to type. A line past the end means the last line, and the dialog says why it refuses anything else (`app/lib/core/editor/line_target.dart`). The page moves the cursor with `cmd.gotoLine`, which clamps both numbers to the text and centres the cursor, and the editor gets the keyboard back.

### Undo and redo

The palette's Undo and Redo run CodeMirror's `undo` and `redo` through `cmd.exec`. In the editor, Ctrl+Z, Ctrl+Y and Ctrl+Shift+Z are CodeMirror's own keys. The symbol toolbar's Undo and Redo keys run the same commands, and are enabled from the page's `editor.history` reports (§9).

### Protocol

W6 adds the `search.state` event and three forwarded shortcuts: `find`, `replace` and `gotoLine`. `search.set` and `cmd.gotoLine` have been in the protocol since W1. `PROTOCOL_VERSION` stays 1. The page is built into the APK with the app, from the same commit, so the two never meet at different versions on a device. The version guards against a stale development bundle, and either side rejects a message type it does not know as `unknown_type`.

## 9. Symbol toolbar and keyboards (as built in W6)

### The toolbar

The toolbar is the last row of the editor pane, so it sits on the soft keyboard (`app/lib/features/workbench/panels/symbol_toolbar.dart`). From the left: Tab, Shift+Tab, the symbols, Undo, Redo and the four cursor arrows, in a row that scrolls. A hide-keyboard key is pinned at the end. Every key is a 48 dp touch target under a hairline (`CfSymbolToolbar`, 49 dp in all). Its face is drawn inset, and a screen reader hears what the key types ("Insert braces").

- **Presets** follow the active file's language family (`app/lib/core/editor/toolbar_keys.dart`): JavaScript, JSX, TypeScript and TSX share one row, and Python, HTML, CSS, JSON and Markdown have their own. Anything else gets the general row of the original design (§3). *Compact* keeps Tab and the first six symbols; *Off* removes the toolbar.
- **Your keys** (Settings → Appearance) replace the language's symbols everywhere. They are typed separated by spaces, and at most 40 keys of up to 8 characters are kept.
- **Pairs.** A key whose last character closes the one before it (`()`, `""`, `${}`, `=""`) leaves the cursor between them, through `cmd.insert`'s `cursorOffset`. Long-pressing gives the other variant: a lone opener its pair, a pair its lone opener.
- **Focus.** The toolbar is wrapped in `ExcludeFocus`, and its keys cannot request focus. A tap never moves Flutter's focus, so the WebView keeps Android's focus and its keyboard. A widget test can't show that, because `tester.tap` never leaves Flutter. The phase gate therefore touches the keys through `adb shell input tap` (below).
- **Live only while the editor has the keyboard** (`editor.focus`). Otherwise a key would type into a document while the user types somewhere else, such as the find bar. Undo and Redo follow each document's `editor.history`. Hide keyboard blurs the page, and Chrome closes the keyboard it opened. When an app field has the keyboard, that field is unfocused instead.

### Tab

The new `insertIndent` command is the Tab key, on the toolbar and on hardware keyboards (`editor/src/editor/indent.ts`). It indents the selected lines; at an empty cursor it inserts spaces up to the next indent stop, as VS Code does, or a tab character when the indent unit is a tab. CodeMirror's `indentWithTab` binding, which it replaces, indented the whole line even from a cursor in the middle of it. CodeMirror's `insertTab` would type a literal tab. Shift+Tab is `indentLess`. The command is an addition to `cmd.exec`'s list, so `PROTOCOL_VERSION` stays 1 (§8).

### Keyboards

- **Soft keyboard:** `softKeyboardVisibleProvider` reads the window's bottom inset (`app/lib/application/keyboard_state.dart`). The Scaffold takes that inset out of its body's `MediaQuery`, so widgets in the body cannot see it themselves.
- **Hardware keyboard:** `MainActivity` reports a typing keyboard that is attached and not hidden (`Configuration.keyboard == KEYBOARD_QWERTY` and `hardKeyboardHidden == HARDKEYBOARDHIDDEN_NO`) over `dev.codeforge/keyboard`. `attached` answers now, and `changed` comes from `onConfigurationChanged` (`app/lib/services/platform/hardware_keyboard.dart`). The manifest handles `keyboard|keyboardHidden|navigation` changes itself, so attaching a keyboard never recreates the activity, and with it the editor's WebView. With a keyboard attached and the soft keyboard down, the toolbar steps aside, because its keys are on the keyboard. It is hidden rather than kept as the slim strip that §3 planned: the strip would take a row of height without offering a key. Android can show the soft keyboard beside a hardware one, through its setting for doing so. Emulators also report a hardware keyboard. Whenever the soft keyboard is up, the toolbar comes back with it, since the soft keyboard has no symbol row (`editor_pane.dart`).
- **Shortcuts:** Android hands every key to Flutter before the focused WebView, and passes it on only if Flutter leaves it unhandled. So the workbench's own shortcuts (§6) act while the editor has the focus too; the page forwards the same keys over the bridge when one reaches it first. Flutter's app-wide defaults would take Tab, Shift+Tab, the arrows, Ctrl+arrows, Page Up, Page Down, Enter, Space and Escape for moving the focus, scrolling, activating and dismissing, so a hardware Tab would move Flutter's focus instead of indenting. Around the page these keys map to `DoNothingAndStopPropagationIntent`, which stops them without consuming them, and they go on to CodeMirror's keymap (`editorPageKeys` in `editor_surface_view.dart`). They act where Flutter's focus is, and the WebView plugin (webview_flutter_android 4.14.1) never tells Flutter when the WebView takes the focus, so Flutter's focus would stay on the workbench and Tab would still move it. The page's own report of its focus (`editor.focus`) therefore moves Flutter's focus to the platform view's own node, within reach of those keys. That node makes the page Flutter's text input target (`TextInput.setPlatformViewClient`). So a Flutter field that gives up the focus, such as the find field when the user taps into the editor, leaves the soft keyboard to the page instead of hiding it, and no stale Flutter input connection takes the page's keys. `test/widget/editor_surface_test.dart` pins the focus and the keys.

### How the gate proves it

`app/integration_test/keys_test.dart` runs on the real page in the emulator. The emulator reports a hardware keyboard, as AVDs do. So the gate turns on Android's setting to show the soft keyboard beside one for this test, logs Android's configuration and the input method, and puts the setting back afterwards; the test asks for the setting again first (`beside 1`), for a retried attempt. The test first checks `MainActivity`'s answer against the app, and the toolbar against both: it must be away beside a hardware keyboard while the soft keyboard is down. If no soft keyboard comes up after the tap, the test unplugs the keyboard through the app's keyboard source, and its evidence line says so. The test asks for input in its log, one request at a time (`KEYGATE <run>.<n> tap <x> <y>`, `key <KEYCODE>`, `keys <KEYCODE>…`, or `beside 1` and `beside 0` to turn the setting on and off; the run part keeps a retried test's requests apart from the previous attempt's). It prints them in the root zone, because a print inside a test goes to the test runner rather than to the device log. The integration-test binding drops touches that come from the device unless told otherwise, so the test lets them through (`shouldPropagateDevicePointerEvents`) for its touches and turns that off again before it ends, as the binding requires. The injector in `app/tool/ci/emulator_gate.sh` polls the log with `logcat -d` for the newest request and answers each new one with `adb shell input tap` or `input keyevent`, and chords as described below. The test then waits for the effect:
- a real tap in the editor brings up the soft keyboard;
- the toolbar's `()` and Tab keys, under a real touch, type at the cursor, and the editor keeps both its focus and the keyboard;
- then the keyboard as Android has it by default: the gate turns the setting off again (`beside 0`), the hide key drops the focus, and the editor is tapped again; with the soft keyboard down the toolbar must step aside (whether the input method keeps a soft keyboard up anyway is its own call, and goes into the evidence: Gboard kept it up in some runs and not in others);
- Tab, Shift+Tab, Ctrl+Z and Ctrl+Shift+Z change the text (each from the text the step before left, so a miss skips the rest);
- Ctrl+S saves; Ctrl+Tab moves to the next tab in the strip's order, wrapping around (the workspace's own `main.js` is open too, so after the test's file comes `main.js`), and Ctrl+W closes it; Ctrl+F and Escape open and close the find bar, and Ctrl+Shift+P and Escape open and close the palette.

The injector writes chords to the emulator's hardware keyboard device (`sendevent`, each change followed by a sync report), so Android reports them as that keyboard's. It finds the device by its keys (both Ctrl and Tab) and logs it, and `keys_getevent.txt` records what the input devices reported during the test. Writing to an input device takes adbd as root: the shell user may read input devices but not write them (gate 42509926650 got Permission denied), and the gate's google_apis image is a userdebug build that allows `adb root`. The gate logs the build type and the shell user's id. `input keycombination` is no good for chords. It injects from Android's virtual keyboard device, and the modifier's own press carries no meta state. Flutter 3.47.9 trusts a virtual device's meta state and does not make up the press, so it never sees the modifier held, and Ctrl+Tab reaches the app as a plain Tab (gate 42497788524 logged exactly that). The emulator console's `event send` was accepted but reached nothing (gate 42507384710). The injector falls back to `input keycombination` if the device refuses, and logs it.

A step or check that fails is recorded, the rest still run, and the test fails at the end, so one run reports on all of them. When a step times out, the test prints the text, the cursor, where the focus is, and every key Flutter received since the request, with the keys held with it (a `HardwareKeyboard` handler that lets each key go on). It also prints every change of the active tab and every shortcut the page forwarded, all timed within the step. That is how gate 42515305565 showed Ctrl+Tab working: the tab changed to `main.js` the moment Tab went down, while the test still expected the other test file.

## 10. Large files (as built in W7)

The phase gate measures large documents on the emulator: `app/integration_test/large_files_test.dart` with `editor/tool/large_cdp.mjs`, reported in `app/ci-results/gate/large_files.txt`. The policy below follows from its first complete run, 42616081317.

### The policy

`app/lib/core/editor/large_files.dart` holds both limits.

- **Plain text above 512 KiB.** A document longer than 524,288 characters (UTF-16 code units, as the page and the protocol count text) that would be highlighted opens as plain text. Without a parser the page does no syntax highlighting, folding, syntax-aware indentation (a new line keeps the previous line's indentation) or comment toggling. Bracket matching, bracket closing, search, go to line, undo and the journal all stay. The boundary is the one the journal already draws for large documents (§7), which snapshot at most once a minute.
- **A banner says what is off.** It reads "Large file: opened as plain text, without highlighting or folding, so typing stays fast.", with *Highlight anyway* and a dismiss cross. The status strip's language chip turns amber and its tooltip says the same.
  - *Highlight anyway* re-highlights the same document (`doc.setLanguage`), so undo and the cursor stay. The choice lasts until the tab closes and is not remembered across restarts.
  - A `.txt` file loses nothing, so it gets no banner.
  - The banner gives way to the journal's warning. It shows only when the pane can keep two touch rows of the editor below it, with the keyboard up too; taller text scrolls inside it.
- **When the policy decides:**
  - on open;
  - when a journaled document comes back after a kill (§7). A document kept plain for its size was journaled as plain text, so the policy decides again from its path;
  - on Save As. A highlighted document stays highlighted under its new name; a plain one meets the policy again.

  It does not decide while typing: a document that grows past the line keeps its highlighting until it is opened again.
- **Refused above 10 MiB.** `maxTextFileBytes` is checked against the file's size before anything is read, and the message gives both sizes ("big.log is 12.3 MB: the editor opens files up to 10 MB."). Sizes round up to a tenth, so a file over the limit never reads as the limit. 10 MiB is the largest size the gate measured end to end: open, type and save.

### Why these numbers

Gate 42616081317 ran a debug APK on the emulator. Software rendering bounds every frame-timed number there, so compare the columns with each other, not with the budgets. Typing is 60 real key events at the middle line, timed from input to the next frame.

| | 1 MiB js | 1 MiB txt | 5 MiB js | 5 MiB txt | 10 MiB js | 10 MiB txt |
|---|---|---|---|---|---|---|
| typing median / mean (ms) | 44.2 / 50.8 | 27 / 29.9 | 56.4 / 61.7 | 41.8 / 41.2 | 60.3 / 65.0 | 28.2 / 42.1 |
| go to the middle line (ms) | 119 | 6 | 90 | 5 | 47 | 42 |
| long tasks after the open | 6, 594 ms | 1, 51 ms | 5, 534 ms | 1, 162 ms | 5, 691 ms | 1, 267 ms |
| open, until the page shows it (ms) | 163 | 123 | 424 | 439 | 824 | 800 |

- **Highlighting costs at every size.** Typing is 1.4 to 2.1 times slower (median and mean). A jump to the middle takes about 100 ms more at 1 and 5 MiB, and the open is followed by half a second or more of long tasks.
- **The cost hardly grows with size.** Typing is slower by 15 to 30 ms (mean) from 1 MiB to 10 MiB, which suggests a cost per edit rather than one proportional to the length.
- **The line sits below 1 MiB.** On a phone (W3, realme C51), a highlighted 1 MiB document typed at a p95 of 133 to 136 ms against the 32 ms budget (ADR-0004), so it has to open as plain text. The gate's 1 MiB file (1,048,614 characters) is twice the threshold.
- **Memory.** The release build restoring a session with the 1 MiB file open took 236 MB (app 137.8 + renderers 98.2), within the 250 MB budget.
- **Not measured:** very long single lines (minified files), documents between 512 KiB and 1 MiB on a phone, and line counts; the policy counts characters only.

### With the policy

Gate 42659207710 measured the same files with the policy in place (`large_files.txt` in evidence b303746); the table is that run. Gates 42665305004 and 42676631509 repeated it. Hosts differ from run to run (in 42665305004 every column was 1.4 to 2 times higher), so each run is read on its own.

| | 512 KiB js | 1 MiB js | 1 MiB txt | 5 MiB js | 5 MiB txt | 10 MiB js | 10 MiB txt |
|---|---|---|---|---|---|---|---|
| opened as | JavaScript | plain text | plain text | plain text | plain text | plain text | plain text |
| typing median / p95 (ms) | 50.6 / 152.7 | 28 / 73.3 | 23.8 / 75.3 | 35 / 110.6 | 24.5 / 78.1 | 26 / 70.8 | 25.9 / 76.8 |
| long tasks after the open | 6, 567 ms | none | 1, 63 ms | 1, 297 ms | 1, 190 ms | 1, 421 ms | 1, 345 ms |
| open, until the page shows it (ms) | 169 | 151 | 159 | 613 | 573 | 1125 | 1055 |
| save (ms) | 86 | 113 | 116 | 397 | 338 | 540 | 704 |

- **Over the line, a `.js` file types like a `.txt` file.** Without the policy, the highlighted `.js` files typed 1.35 to 2.1 times slower (median) than the `.txt` files of the same size. With it, the ratio was 0.9 to 1.2 in the three runs, apart from 1.4 at 5 MiB in one.
- **Highlighting's long tasks are gone above the line.** In all four runs, a highlighted open was followed by 4 to 6 long tasks, 0.3 to 0.7 s in all. Over the line, a `.js` file has at most two, like the `.txt` files.
- **Below the line, highlighting still costs.** In the three runs, the highlighted 512 KiB file, half the size, typed 1.4 to 2 times slower (median) than the 1 MiB `.js` file as plain text.
- **Release memory** with the 1 MiB file restored was 224.5 to 227.6 MB as plain text in the three runs, against 236 MB highlighted in the run without the policy. All four are within the 250 MB budget.
- **Opening and saving** grow with the size, whatever the language. In this run, opening took about 0.6 s at 5 MiB and 1.1 s at 10 MiB, about half of it on the app's side (reading and decoding, in a debug build).
- The session store's costs at these sizes are in ADR-0008.

## 11. Diffs in the editor (as built in Phase 7 W5, with the revert command in W6)

A diff is not a view of its own: it is a way of showing a document that is already open. The document keeps its id, its undo history, its journal and its tab, so everything the diff offers is an ordinary edit, and *Revert this change* is undone with Ctrl+Z and written with Save like any other.

### The page

`editor/src/editor/diff.ts` wraps `@codemirror/merge` 6.13.0 (MIT, and every one of its dependencies was already in the tree, so it adds one package). Two shapes:

- **Inline (`unifiedMergeView`)** — one column: the document, with the older lines drawn around it and a *Revert this change* button on each change. It goes into the `diffSlot` compartment of the document's own state, so opening and closing a diff is a reconfiguration, not a new document. The button is only offered for a document the user can edit: `inlineDiff(original, editable)` passes `mergeControls: false` for a read-only one, because `rejectChunk` dispatches straight at the view and the read-only facet stops commands, not raw dispatches — a revert button on a commit's text would work, which would be a lie.
- **Split (`MergeView`)** — two columns, for a read-only document only. `MergeView` builds its own DOM and its own two `EditorView`s, so it cannot reuse the controller's view: it mounts into a `cf-split-diff` sibling div while the main view is hidden (`display: none`), and unmounts on `diff.close`, on `doc.close`, when another document is activated, and on destroy. `configure` and `doc.setLanguage` rebuild it, so the appearance and the highlighting follow the app.

`@codemirror/merge` hardcodes its own greens and reds, so `diffTheme` overrides every one of its selectors with the palette's `diffAdded` and `diffRemoved` (`editor/src/editor/palette.ts`), which are the design system's `success` and `danger` at 18 % alpha over the editor's background, so the code on a changed line keeps its contrast. The same theme makes `.cm-revertChunk` and `.cm-collapsedLines` 48 dp tall, since they are touch targets.

### The protocol

Two more host → editor types, with fixtures both sides run (`editor/test/fixtures/protocol/`):

- `diff.open {docId, original, mode}` — `original` is the older text, `\n` only and at most `MAX_DIFF_CHARS` (512 KiB, the same line §10 draws for plain text); `mode` is `inline` or `split`. It is answered with `{mode, chunks}`: the layout drawn and how many changes it found. A document already showing a diff takes the new one. `split` for a document that can be edited is refused as `bad_payload`.
- `diff.close {docId}` — the document stays open, with every change made through the diff. Closing a diff that is not there is not an error.

**And one command** (W6): `cmd.exec {command: 'revertChunk'}` makes the edit the *Revert this change* button makes, for a test that cannot reach a button inside the WebView. It takes the change the cursor is in, else the first one after it, else the first of all, and calls `rejectChunk` at that chunk's position on the document's side (`chunk.fromB`); it answers false when no diff is shown or nothing is left to revert. What the host hears is an ordinary `doc.changed`, and Ctrl+Z takes it back, because it is the same edit the button makes. It is in `EDITOR_COMMANDS`, in the controller's `COMMANDS` and in Dart's `editorCommands`, like every other command.

`DIFF_MODES` and `MAX_DIFF_CHARS` exist in `editor/src/protocol/types.ts` and as `diffModes` and `maxDiffChars` in `app/lib/core/editor/protocol.dart`; the cross-language contract tests check both lists, and `maxDiffChars` is asserted equal to `plainTextAboveChars`.

### The host and the app

`EditorHost.openDiff(docId, original:, mode:)` and `closeDiff(docId)` hold a diff in the shadow document (`EditorDiff`), so a page that restarts is shown it again after the documents are reopened — a diff is part of what the page was showing. The host refuses a `split` for a document that is not read-only before it reaches the page, refuses `\r`, and refuses an older text past `maxDiffChars`.

`DocumentController` has the two ways in:

- **`showDiff(path, original:, against:)`** — the open document against the older text, inline, editable. `against` is what the pane says it is compared with.
- **`openRevision(filePath:, revision:, label:, text:, original:, against:, wide:)`** — a file as some commit left it, read-only, in a tab of its own keyed `path@hash` (`DocumentRevision`). It is two columns when `wide`, one otherwise. A revision tab has no file behind it: it is never saved, never watched, never disk-checked, and not written into the session, so the next start does not reopen it. Its tab reads `main.js at a1b2c3d`.

`hideDiff(path)` ends either. Since a two-column diff stands in for the editor, another document coming into it ends that comparison — in the page (`dropSplitUnless`), in the host's shadows, and in the controller's state, so the banner never says what the page is not showing.

**Too large to compare** is decided in the controller, not the page: if either text is past `maxDiffChars`, nothing is asked of the page and the document is simply open, with the banner saying it is too large to compare here. That is how a file over the line is still offered.

The pane's banner (`diff_notice` in `editor_pane.dart`) says *Showing 2 changes against the staged version.*, or *Nothing differs from the last commit.*, with *Stop comparing*. It is the last banner to take room: the journal's warning, a disk conflict, a deleted file and the large-file notice all come first.

### What chooses the older text

`application/git/git_diff_controller.dart` is the piece between git and the editor (GIT_ARCHITECTURE §3.4). A tap on a changed file in the Source control panel opens the file and compares it with the staged version while its changes are unstaged, or with the last commit once they are staged; a new file is compared with nothing; a renamed file is read at the name it had; a long press opens the file alone. A tap on a file in a commit's sheet opens that commit's text read-only against the commit before it — two columns on an expanded window (over 840 dp), one otherwise. The read runs while the file is already open, so a tap shows the file at once and the comparison a moment later.

### The bundle

`editor.html` is 876.5 KiB, **319.7 KiB gzipped** against the 1.5 MiB budget (`tool/verify_bundle.mjs` reports 327,388 B of 1,572,864 B, sha256 `25a452f8…`, 28 packages); the merge view cost 10,315 B gzipped, 2.1 % of the budget. The verifier also drives the built page: it opens a diff, checks that one *Revert this change* button is offered, clicks it, and checks that the older text came back as one `doc.changed` the host hears. Since W6 it also runs `revertChunk` on the built page — the same older text back as one change, and a read-only document refusing it — so the command the Git gate leans on is proved in the bundle that ships, not only in vitest.

## 12. What extensions add to the editor (as built in Phase 8 W3)

A Tier 0 extension contributes snippets, a keymap and simple languages (EXTENSION_API §4.1). None of it is code, and none of it reaches the page as a file: the app parses every file at install and again when it loads the extension, and sends the page the result.

### One message, whole, every time

`editor.contributions` carries `{snippets, keymap, languages}` **in full** on every change. Switching an extension off is the same message with less in it, and three empty lists forget everything — the page keeps no record of what it was told before and there is no message to remove one contribution. `EditorSurfaceView` watches `editorContributionsProvider` and sends it after the frame, exactly as it sends `editor.configure`; it says nothing at all while there is nothing contributed, so an app without extensions sends what it always did.

`EditorHost` keeps the last message and replays it on `editor.ready` **before** reopening the documents, because a document may be opened under a language only that message carries. The page applies it to every open document and rebuilds a split view if one is up.

### Snippets

`setSnippets` in `editor/src/editor/lsp.ts` holds them by language id. They are the **last** source in `autocompletion({override})`, in a `Snippets` section of rank 99 with `boost: -99`: a language server's completions are always above them, which is the rule from LSP_ARCHITECTURE §2. The source matches `/[\w$+.-]+/` so a prefix like `.gitignore` or `c++` can be typed, and `snippetTemplate` reads the editor's own `${name}` fields — `\$` is a dollar, and a `${` that the body escaped stays a brace.

### Keys

The bindings are installed as `Prec.highest(keymap.of(...))` in the controller's keys slot, above the editor's own: an extension **may** take a CodeForge key, and the app shows that it did rather than losing the key quietly (`extension_keymap.dart`). A binding whose command is an app shortcut is posted to the host; an editor command runs in the page; with no active document it does nothing and returns false, so the key falls through.

### Languages

`languageParser(spec)` in `editor/src/editor/contributions.ts` builds a CodeMirror `StreamParser` from literal lists only — longest-first operators, whole-word keyword, type and constant sets, line and block comments, at most eight string rules with their escape, numbers, identifiers and brackets — and `StreamLanguage.define` makes it a language. Nine `cf*` token names map onto the editor's own highlighting, so a contributed language is coloured by the app's theme, the user's and a contributed one alike. A `depth` counter driven by `indent.increase` and `indent.decrease` answers `indent()`, and `indentUnit` comes with it. Every rule advances the stream: a rule that matched nothing would hang the page on one line.

### Which file gets one

Only a file **the editor itself has no language for** and that is not held as plain text for its size: a `.py` file stays Python whatever is installed, and a 2 MB file stays plain (§10). The final `.`-extension is lower-cased and matched against what the package claimed; a name with no extension, a trailing dot or only a leading one is nobody's.

The host sends `contributedLanguage: '<extension id>/<language id>'` **beside** an unchanged `language`, which stays one of the ten the page knows (`plaintext` for these files). A page that does not know the key — an older bundle, an extension switched off between the message and the open — simply shows plain text. `LANGUAGE_IDS` is frozen at ten; a contributed language never joins it.

The status strip names it: *toml*, with *TOML, coloured by an extension* under a press. `contributedLanguageProvider` answers both the chip and what the host is sent, so the two cannot disagree.

### The caps are the installer's

**What it costs the bundle.** `editor.html` goes from 876.5 KiB (319.7 KiB gzipped) to 889.7 KiB (**324.3 KiB gzipped**) of the 1.5 MiB budget: the whole of Tier 0 in the page — the snippet source, the contributed keymap and the stream parser — is **4.6 KiB gzipped**, 0.3 % of the budget, and no new package.

`validate.ts` and `protocol.dart` hold the same numbers `Tier0Content.kt` enforced at install — 200 snippets a language, 128 bindings, 64 languages, 512 words of 40 characters, 8 string rules, 8 brackets of exactly two characters, an indent unit of 1 to 8 — and a command must be one of `APP_SHORTCUTS` or `EDITOR_COMMANDS`. Nothing is trusted twice because it was checked once: the message is validated like every other.
