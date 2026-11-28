# CodeForge Architecture

**Status:** Accepted for Phase 1 · as built through Phase 2 in §2.4–§2.7, Phase 3 in §2.8, Phase 4 in §2.9–§2.10 and §3, Phase 5 in §2.11 and §3, Phase 6 in §2.12 and Phase 7 in §2.13 · Decisions recorded in [adr/](adr/) · Audit basis: [EXISTING_RUNTIME_AUDIT.md](EXISTING_RUNTIME_AUDIT.md)

---

## 1. System overview

CodeForge is a **Flutter application with a Kotlin/Java Android host** that embeds the audited t1 sealed runtime. Five concentric layers, strict dependency direction (outer → inner, never reverse):

```
┌────────────────────────────────────────────────────────────────┐
│ FLUTTER UI (Dart)                                              │
│  design_system/   workbench shell   feature screens            │
│  (widgets only — no business logic, no platform calls)         │
├────────────────────────────────────────────────────────────────┤
│ APPLICATION CORE (Dart)                                        │
│  Riverpod controllers · GoRouter · command registry            │
│  workspace state · settings · error handling · logging         │
├────────────────────────────────────────────────────────────────┤
│ SERVICE LAYER (Dart interfaces + fake/native implementations)  │
│  FileService · EditorBridge · TerminalService · RuntimeService │
│  GitService · LspService · SearchService · ExtensionService    │
├────────────────────────────────────────────────────────────────┤
│ PLATFORM BOUNDARY                                              │
│  Pigeon (request/response, typed) · EventChannel (streams)     │
│  WebView JS bridge (editor/terminal frontend, validated)       │
├────────────────────────────────────────────────────────────────┤
│ ANDROID HOST (Kotlin) + VENDORED RUNTIME (Java/C)              │
│  RuntimeHost · SessionRegistry · StorageBroker · WebView host  │
│  sealed-runtime · harness-core (subset) · PTY JNI · preload    │
│  sealed userland: node 26 · python · git · bash · perl · ruby  │
└────────────────────────────────────────────────────────────────┘
```

### 1.1 Process & component model

- **One Android app process** hosts: the Flutter engine, Kotlin host services, and child Linux processes (shell, node, python, git, LSP servers) spawned via the PTY/exec layer. Child processes are **not sandboxed from the app** — same UID. We say so plainly (SECURITY.md); isolation claims are limited to what Android actually provides (app sandbox vs. the rest of the OS, SAF consent for shared storage, WebView renderer isolation).
- **WebViews are renderers, not authorities.** The editor WebView (CodeMirror 6) and, from Phase 5, the terminal WebView (xterm.js, ADR-0006) load only bundled local assets via `WebViewAssetLoader` (`https://appassets.androidplatform.net/`), with a strict CSP, no network, no file access, and a single validated message bridge. All filesystem/process power lives in Kotlin/Dart services; the bridge enforces an allowlist of operations scoped to the open workspace.
- **LSP servers and tools run as runtime child processes** (node/python from the sealed userland), supervised by the Kotlin host, spoken to over stdio JSON-RPC piped through the platform boundary. Never inside a WebView. *As built in Phase 6: Pyright and typescript-language-server under the runtime's node, through `LspHost`, at most two at once; Dart's clients speak JSON-RPC to them in whole messages through the Pigeon `LspApi` (§2.12, LSP_ARCHITECTURE.md).*

### 1.2 Communication contracts

| Channel | Mechanism | Payload | Direction |
|---|---|---|---|
| Dart ↔ Kotlin commands | **Pigeon** generated typed APIs (v29.x) | request/response, versioned schema | both |
| Kotlin → Dart events | **EventChannel** | runtime state, process output, file-change events, diagnostics | push |
| Dart ↔ editor WebView | `webview_flutter` JS bridge + `postMessage` | incremental document deltas (CM6 change sets), never whole-file-per-keystroke | both |
| Kotlin ↔ Linux processes | PTY (JNI) / `ProcessBuilder` + pipes | bytes / JSON-RPC (LSP) | both |
| Dart ↔ JS schema | shared JSON schema in `packages/bridge_protocol/` (Dart) + `editor/src/protocol/` (TS), contract-tested both sides | one source of truth for message shapes | — |

**As built (Phase 5):** the terminal's output reaches Dart through a Pigeon Flutter API (`TerminalEvents`), as the runtime's and search's events do, rather than an EventChannel; the credit window bounds what is in flight (ADR-0014). Kotlin reaches a shell through the launcher's pseudo-terminal relay, a child process, not JNI. Since W6 host messages reach the terminal page through a MessagePort the host gives it, and the page's messages still come through its JavaScript channel (TERMINAL_ARCHITECTURE §2.2). The terminal protocol v1 is the editor protocol's twin: `editor/src/terminal/` ↔ `app/lib/core/terminal/terminal_protocol.dart`, with shared fixtures.

Rules: every bridge message carries `protocolVersion`, `requestId`, `type`; unknown types/versions are rejected and logged, never silently ignored. Bridge handlers validate paths against workspace roots (canonicalized, symlink-aware) before any I/O.

## 2. Flutter application structure (feature-first Clean Architecture)

```
app/lib/
├── main.dart                    # bootstrap only: error zone, ProviderScope, runApp
├── bootstrap/                   # startup sequence, lifecycle observers, DI wiring
├── design_system/               # tokens, themes, typography, spacing, components
│   ├── tokens/                  # color/spacing/radius/motion/elevation constants
│   ├── theme/                   # ThemeData builders (dark primary, light)
│   └── components/              # CfButton, CfNavBar, CfPanel, CfListItem, CfSheet…
├── core/
│   ├── errors/                  # Failure taxonomy, Result<T>, error reporting
│   ├── logging/                 # structured logger, ring buffer, redaction
│   ├── utils/                   # pure helpers
│   └── platform/                # PlatformInfo, breakpoints, keyboard detection
├── services/                    # abstract interfaces + impls (one dir per service)
│   ├── files/  editor/  terminal/  runtime/  git/  lsp/  search/  settings/
│   └── …/fake/                  # in-memory fakes for tests & pre-integration phases
├── features/                    # one dir per feature, same internal shape
│   ├── home/  workbench/  explorer/  editor/  terminal/  search/
│   ├── source_control/  extensions/  run_debug/  settings/
│   └── <feature>/
│       ├── presentation/        # screens, widgets (consume controllers only)
│       ├── application/         # Riverpod controllers/notifiers, feature state
│       └── domain/              # entities, value objects (pure Dart)
└── routing/                     # GoRouter config, guards, deep links, shell routes
```

**Dependency rules** (enforced by review + CI import lint):
1. `presentation` never imports services directly — only `application` providers.
2. `application` depends on service **interfaces**, never Kotlin/Pigeon types.
3. `services/*/native` is the only place Pigeon/EventChannel types appear.
4. `design_system` imports nothing from features; features import design_system.
5. `domain` is pure Dart (no Flutter imports) — unit-testable on the host.

### 2.1 State management (Riverpod 3.x)

- Controllers are `Notifier`/`AsyncNotifier` with immutable state (`freezed`-style sealed classes; we start with hand-written immutables + `copyWith` to keep codegen surface small, revisit if boilerplate grows).
- Scoping: app-level (settings, runtime status), workspace-level (open project, tabs, layout), session-level (terminal sessions, LSP connections) via provider families and `autoDispose`.
- No `StatefulWidget` business logic; widgets watch providers and dispatch intents.

### 2.2 Navigation (GoRouter 18.x)

- Shell route for the workbench (adaptive scaffold owns activity destinations: Explorer / Search / Source Control / Extensions / Run & Debug / Settings).
- Routes: `/` (home/project picker), `/workspace` (workbench shell), `/settings/*`, `/onboarding` (first-run runtime status, Phase 4+).
- State restoration: current workspace + active activity + open tabs persisted (Phase 2+ via Drift); URL strategy keeps deep links testable.

### 2.3 Error handling & logging

- `Result<T>` / typed `Failure` hierarchy (`StorageFailure`, `RuntimeFailure`, `BridgeFailure`, `ProcessFailure`, …) mirrors t1's typed provisioning errors — never bare exit codes across the boundary.
- Central error zone in `bootstrap/`; UI shows actionable messages with a "details" sheet (log excerpt), pattern proven in t1's provisioning UI.
- Structured logs (level, tag, event, fields) to a bounded on-disk ring buffer; secrets (tokens, keys) redacted at the logger, not at call sites.

### 2.4 As built in Phase 1 (deltas from the plan in this document)

- **Layout of `lib/`:** app-level Riverpod controllers and the GoRouter configuration live in `lib/application/` (one shared layer) instead of per-feature `application/` folders plus a top-level `routing/`; features (`home`, `workbench` + `panels`, `palette`, `settings`) are flat `presentation`-only folders. Splitting a feature into presentation/application/domain happens when it gains real domain logic. The editor (Phase 2 W2) did not need a split folder, because its parts map onto the existing layers: the protocol mirror and document model in `core/editor/` (pure Dart), the WebView surface and page verification in `services/editor/`, the editor host in `application/editor/`, and the widgets in `features/workbench/panels/`. The import lint already enforces those boundaries. The W3 engine benchmark follows the same split: the benchmark pages and their WebView in `services/editor/bench/`, the frame timing recorder in `services/perf/`, the runner in `application/bench/`, and the developer screens in `features/settings/developer/`. The CI import lint (`tool/lint_imports.dart`) enforces what exists today: `design_system` and `services` never depend upward (on features, application or each other), `core` stays pure Dart, and a feature reaches another feature only through the workbench (the panel composition root) or the shared palette. **Gap vs. rule 1:** Phase 1 features still import service-layer value types (`settings_model`, `shell_state`, `contracts`), and home, the workbench and the explorer call the `FileService` provider (`application/providers.dart`, backed by the in-memory fake) directly rather than through a controller. Routing that access through application controllers, and adding the rule to the lint, is a Phase 2 task, done before real file I/O replaces the fake. **Done in W4** for file access (§2.5); the value-type imports remain.
- **Routes:** `/`, `/workspace`, `/settings`, `/settings/appearance`, `/settings/about` (and `/settings/gallery` in debug builds; `/settings/editor-benchmark`, `/settings/frame-timing` and, since Phase 3 W6, `/settings/logs` in debug and profile builds). The workbench is a plain route whose activities (Explorer, Search, …) are in-page panels, not a `StatefulShellRoute` — nothing behind them is navigable yet. Top-level destinations are reached with `go()`; on `/workspace` and `/settings` a `PopScope` turns system/predictive back into "go home" (matching their back arrows), home lets back leave the app, and unknown locations land on home (`onException`). Covered by `test/widget/navigation_test.dart`.
- **Persistence (Phase 1):** two versioned `shared_preferences` envelopes — `codeforge.settings.v1` (write-through) and `codeforge.shell.v1` (last restorable route, activity, terminal stop, panel sizes; 400 ms debounce, flushed on pause and dispose) — decoded tolerantly (corrupt or future payloads fall back to defaults per field). Open tabs are intentionally not persisted until the editor exists (Phase 2, Drift).
- **Renderer:** Impeller, Flutter's default, since Phase 3 W6; Skia (Impeller disabled in the manifest) in Phases 1–2 — see TECH_STACK.md §1.
- **Errors & logging:** `Result<T>` (`Ok`/`Err`) and the sealed `Failure` family (`StorageFailure`, `BridgeFailure`, `RuntimeFailure`, `ProcessFailure`, `UnexpectedFailure`) as planned; the error zone is `lib/bootstrap.dart` (`runZonedGuarded`, `FlutterError.onError`, `PlatformDispatcher.onError`). The logger keeps a bounded **in-memory** ring buffer (500 records) with redaction at the logger and an injectable sink (debug console). The on-disk sink and the user-facing "details" sheet arrive with the storage layer in Phase 2.
- **Workbench panels (phone):** the explorer is a draggable sheet as planned, but the terminal is a fixed-stop panel above the status strip, not yet the draggable bottom sheet of §5. The top bar toggles it closed ↔ half and its header closes it. Peek and full are laid out and overflow-tested but have no control until the real terminal arrives (Phase 5). **As built in Phase 5 W3:** the full stop is the panel's *Maximize* (its menu, with *Restore size*), and the top bar's toggle opens the panel at half or closes it. Peek still has no control, and the panel is still not the draggable sheet of §5 (TERMINAL_ARCHITECTURE §3).
- **Soft keyboard:** the workbench sizes its terminal from the height the Scaffold actually leaves the body, never from the screen. While the IME is up, `MediaQuery.viewInsets` reads 0 inside the body, and screen-based sizing squeezed the editor until it overflowed (found by phase gate 42110297015). The terminal yields first and hides below 60 dp; the editor pane, nav rail and command palette never overflow (`test/widget/keyboard_insets_test.dart`). The floating symbol toolbar above the IME (§5) arrives with the editor in Phase 2.

### 2.5 As built in Phase 2 W4 (files, documents, tabs)

- **`FileService` contract** (`lib/services/contracts.dart`): `openWorkspace`, `listDirectory`, `readText` → `TextFile` (text with `\n` breaks, its `TextFormat` (line ending and BOM), a `FileStamp` (modified time and size), and whether line endings were mixed), and `writeText(path, text, format:, mode: replace | createNew, expected: stamp)` → the new stamp. Failures are a `FileFailure` carrying a `FileProblem`. Paths are workspace-relative strings checked by `core/files/workspace_path.dart`. Details: EDITOR_ARCHITECTURE.md §6.
- **On `dart:io`, not a Kotlin broker.** For an app-private folder, Dart's own file API is direct, needs no channel call per operation, and is tested on a real temporary folder by plain `flutter test`. Kotlin supplies only the folder: MainActivity answers `filesDir` on the `dev.codeforge/paths` MethodChannel (`lib/services/platform/app_directories.dart`). A single method does not justify Pigeon yet. The Kotlin `StorageBroker` of §3 arrived with folders from shared storage in Phase 3 (§2.8), whose `content://` documents `dart:io` cannot open, behind the same contract; projects stay on `dart:io`.
- **Controllers:** `WorkspaceController` (the open workspace and explorer listings, refreshed after writes), `DocumentController` (documents and tabs; EDITOR_ARCHITECTURE.md §6) and `workbenchIntentsProvider` (palette commands and shortcuts from Flutter or the editor page, carried out by the workbench screen, which can show dialogs). No feature reads `fileServiceProvider`; `tool/lint_imports.dart` fails the build if one does. Features still import service value types (`FileEntry`, `WorkspaceRef`, the settings and shell models).
- **Persistence:** open tabs and the active tab joined the `codeforge.shell.v1` envelope; restored paths are re-validated. **Migration:** none needed, so the schema version stays 1. Envelopes written before W4 decode with no tabs (the workbench then opens `main.js`), and earlier builds ignore the new fields. Drift (ADR-0008) takes tabs over in W5, together with the journal of unsaved text.
- **Fakes:** the app no longer ships an in-memory file service; widget tests use `test/support/memory_file_service.dart`, which applies the production path rules and codec.

### 2.6 As built in Phase 2 W5 (zero-loss persistence)

- **`SessionStore` contract** (`lib/services/storage/session_store.dart`): `touchWorkspace`, `loadTabs` / `saveTabs` (order, active tab, selection, scroll), `loadJournal`, `writeSnapshot(snapshot, restart:)`, `appendChange`, `discardJournal`. Every call returns a `Result`. `DriftSessionStore` implements it over the Drift database (`app_database.dart`, schema v1: `workspaces`, `open_tabs`, `journal_documents`, `journal_changes`). `MemorySessionStore` stands in for it in tests.
- **Opening the database.** `sessionStoreProvider` opens `<filesDir>/codeforge.sqlite` lazily, on its first use, in a background isolate (`NativeDatabase.createInBackground`). The folder comes from the same `dev.codeforge/paths` channel as the workspace. WAL mode and `synchronous = NORMAL` are set when it opens. A failure to open or write becomes a logged `StorageFailure`, and the editor shows it as a banner ("Unsaved changes are not being backed up, so a crash would lose them. Save your files to keep them safe."); it never crashes the app. SQLite comes from the `sqlite3` package's build hook (a prebuilt, hash-checked library per ABI), so there is no `sqlite3_flutter_libs` and no NDK build.
- **The hot-exit journal** (`lib/application/documents/document_journal.dart`), owned by `DocumentController`, writes what EDITOR_ARCHITECTURE.md §7 describes. All writes go through one queue, in the order they were asked for. Each snapshot replaces the document's stored changes in one transaction.
- **Lifecycle.** Unsaved text reaches the database as it is typed, so nothing waits for a lifecycle event. On pause, `app.dart` still runs `DocumentController.checkpoint()` (flush the page, snapshot every journal with new changes, save tabs), but only if the controller exists. A renderer crash is a process death: webview_flutter_android 4.14.1 does not expose `onRenderProcessGone`, so Android ends the app with its renderer, and the next start restores from the journal. Rotation keeps the process (the manifest handles orientation changes) and the editor page: the workbench moves its editor pane between the portrait and docked layouts under one `GlobalKey`, so the page does not reload. The journal is not involved.
- **Codegen.** drift_dev 2.35.2 and build_runner 2.17.1 are dev dependencies. CI generates their output (ADR-0008 amendment), so the authoring sandbox, which has no Dart SDK, never needs it.
- **Migration notes (stored data).**
  - *Tabs leave the shell envelope.* W4 stored open tabs and the active tab in `codeforge.shell.v1`. On the first W5 start, when the database has no tabs for the workspace, the envelope's tabs are imported once and the envelope's tab fields are cleared. The envelope's schema version stays 1: the fields remain, empty, so a W4 build reading the envelope finds no tabs and opens `main.js`. W4 envelope tabs carry no selection or scroll, so they import with the cursor at the start.
  - *The database is new.* Schema v1 is the first version and no older database exists, so there is no migration yet. ADR-0008's amendment gives the rule for every later version.

### 2.7 As built in Phase 2 W6–W7 (keyboards, find, large files, dialogs)

- **Keyboards** (`lib/application/keyboard_state.dart`):
  - `softKeyboardVisibleProvider` reads the window's bottom inset, which a Scaffold body cannot read itself.
  - `hardwareKeyboardProvider` follows a `HardwareKeyboardSource`. On Android that is `MainActivity` reporting its configuration over the `dev.codeforge/keyboard` MethodChannel (`lib/services/platform/hardware_keyboard.dart`); tests replace it.
  - The symbol toolbar reads both (§5).
- **Find and replace** (`lib/application/editor/find_controller.dart`) drives the page's single search session over protocol v1 (`search.set`, `search.state`) and follows the active tab (EDITOR_ARCHITECTURE.md §8).
- **Large files** (EDITOR_ARCHITECTURE.md §10):
  - The policy is pure Dart in `lib/core/editor/large_files.dart` (`plainTextAboveChars`, `opensAsPlainText`).
  - The refusal size, `maxTextFileBytes` (10 MiB), lives with the codec (`lib/core/files/text_codec.dart`). `LocalFileService` checks it with `stat` before reading.
  - `DocumentController` decides between plain and highlighted text at open, at restore and on Save As, never while typing. The editor pane shows the banner.
- **Dialogs** (`lib/design_system/components/dialogs.dart`):
  - `CfAlertDialog` is the design system's alert dialog, and the app's six alert dialogs use it. It scrolls its title and content above pinned actions, and tightens its margins when the keyboard leaves less than 480 dp.
  - The command palette stays a plain `Dialog`.
  - Text fields are not dense, so Material keeps them at least 48 dp tall.

### 2.8 As built in Phase 3 (workspaces, folders, watching, logs)

- **Two kinds of workspace** (`lib/core/files/workspace_location.dart`). A *project* is a folder of its own in `<filesDir>/workspaces/<name>` (`services/files/project_storage.dart`): a new one is written under a hidden name and renamed into place, and a deleted one is renamed away before it is emptied. A *folder* comes from shared storage, picked in Android's folder picker, and is named by its grant's tree URI (SECURITY §4.1). The workspace chooses the file service: `LocalFileService` on `dart:io` for projects, `SafFileService` over the storage broker for folders.
- **The larger `FileService` contract:** list, stat, read, write against the expected stamp, create, rename (case-only too), move, copy, delete and `watchFolder`. Both services keep the same strict codec: UTF-8 only, BOM and CRLF kept, binary refused, 10 MiB at most. **Saves to folders are not atomic:** the broker writes in place (mode `"wt"`) and reads the new stamp back, and a document stays unsaved, with its text in the journal, until it has.
- **The storage broker** (`services/files/storage_broker.dart`, implemented by the Pigeon client in `services/files/native/`): every call returns a `Result`, and paths are relative to the grant and checked again in Kotlin, segment by segment (§3).
- **Workspaces** (`application/workspace_switcher.dart`). Home is the launcher: it opens, creates, renames and deletes projects, picks folders, reconnects a folder that moved (the picker opens at its old place) and gives a folder's grant back when it leaves the recents. Each workspace keeps its tabs, unsaved text and explorer view in the session store by an id that never changes, and a switch stores the open documents first. The shell envelope names the open workspace, so a cold start reopens it. **Recents** (`recents_controller.dart`) list the projects, from the store and from their folders, and the folders, each checked through the broker: there, gone, or no longer granted.
- **The explorer** (`file_operations.dart`, `explorer_view_controller.dart`): new file and folder, rename, move, copy, duplicate and delete. Open documents follow every change, and their journal rows move in one transaction. A taken name is never overwritten. The expanded folders and the scroll offset are kept per workspace. **Go to File** (`file_index.dart`) builds its index the first time it opens, skipping `.git` and `node_modules`, and the operations and the watcher keep it current.
- **Outside changes** (`file_watch_controller.dart`, EDITOR_ARCHITECTURE §6). The folders the user can see, 64 at most, are watched one by one: inotify in a project, the provider's change notices in a folder (`FolderWatches.kt`, §3). Notices gather for 300 ms. A changed folder is listed again, and its open documents are compared with their files: a clean one reloads, and one with unsaved text keeps it and shows a banner. Stamps are checked again when the app comes back to the foreground.
- **Logs.** `services/logging/file_log_sink.dart` writes `<no-backup files>/logs/codeforge.log` and keeps the one before it, about 2 MiB together, from records the logger has already redacted. About → Recent logs copies the newest 256 KiB or saves all of it through Android's create-document picker. Debug and profile builds add Settings → Developer → Log viewer, and `ProviderFailureLogger` logs every provider failure (W6).
- **Backup** (ADR-0012): Settings → Privacy has one switch, off by default. The host's backup agent copies the app's data only while it is on, and never the logs (§3).
- **Persistence:** schema v2 (ADR-0008) adds each workspace's kind and place and its explorer view, with a migration from v1 tested from a fixture. Since W6 the journal's digest is taken on a background isolate from 64 KiB (`core/editor/journal.dart`).

### 2.9 As built in Phase 4 W6 (search across files)

- **The model** (`lib/core/search/search_models.dart`): a query with match case, whole word, regular expression and include and exclude globs; results as files of matching lines, each with its line, column, a preview cut around the first match and the matches' ranges; a summary with the outcome (done, stopped at a cap, cancelled, failed), the engine and the counts.
- **The service** (`services/search/search_service.dart`, implemented by the Pigeon client in `services/search/native/`): `start` returns a run, whose updates are batches of files and then one summary; `cancel` asks the host to stop, and the summary still comes. One search runs at a time.
- **The controller** (`application/search/search_controller.dart`) keeps the last query, the files found so far and the summary. It times the first result and the end as the user sees them, and drops everything when the workspace switches.
- **The panel** (`features/workbench/panels/search_panel.dart`) shares the find bar's toggles and field, now in the design system (`design_system/components/inputs.dart`). A tap opens the file through `DocumentController` and moves the editor's cursor with `cmd.gotoLine`. It focuses the editor only when a hardware keyboard is attached.
- **The host** (§3) picks the engine: the runtime's ripgrep for a project while the runtime is ready, CodeForge's own scan otherwise and for folders from shared storage.

### 2.10 As built in Phase 4 W3–W5 (the runtime in the app)

- **The service** (`services/runtime/runtime_service.dart`, implemented by the Pigeon client in `services/runtime/native/`, API `pigeons/runtime_api.dart`): the runtime's state and problem, the install's progress, the start audit, one-shot commands and the tool probes.
- **The controller** (`application/runtime_controller.dart`) keeps the host's newest snapshot. The install is lazy: the workbench asks for the runtime when a workspace opens, and the editor works on its files meanwhile. `RuntimeToolsController` keeps the tool probes.
- **The screens:** the workbench's status strip shows the runtime's state, and Settings → Linux runtime (`features/settings/runtime_screen.dart`) shows its status, the install and start times, the audit, the space used, and each tool against its pinned version (RUNTIME_INTEGRATION.md §3).
- **The edge:** nothing in Dart starts a process. A command is a program name from the runtime's `bin` and its arguments; the host checks, runs, bounds and ends it (SECURITY.md §2.1).

### 2.11 As built in Phase 5 (the terminal and Run)

- **The service** (`TerminalService` in `services/contracts.dart`, implemented by the Pigeon client `services/terminal/native/pigeon_terminal_service.dart`, API `pigeons/terminal_api.dart`): start a session from a spec (a project's folder name or a folder's copy, a program from the runtime's `bin` or the shell, arguments, a size), write, resize, acknowledge, detach and reattach with the host's buffer, end, remove, End all, and the host's sessions and tombstones. Output and changes arrive through the `TerminalEvents` Flutter API. The honest fake stays for tests and hosts without a terminal.
- **The page's host** (`application/terminal/terminal_view.dart`) loads the verified terminal page into its own WebView (`services/terminal/terminal_page.dart`), speaks the terminal protocol v1 (`core/terminal/terminal_protocol.dart`), and when the page announces itself again after a restart, the controller replays the appearance and refills every session from the host's buffer. Since W6 it sends through the host's MessagePort (`services/editor/page_port.dart`).
- **The controller** (`application/terminal/terminal_controller.dart`) keeps the sessions as tabs: UTF-8 output to the page, input and the extra keys, sizes, acknowledgements as credit, links to open, the native-addon banner (`core/terminal/native_addons.dart`). It takes the host's sessions and tombstones when it is made (W5), lets views go in the background and under memory pressure, and draws them again from the host's buffers.
- **Run** (`core/run/run_commands.dart`, `application/run/run_controller.dart`): what a file or a project runs, each run a terminal session, saved first, with its chip, Stop and Run again; for a folder from shared storage, the copy brought up to date first, and the files the runs made, to export (ADR-0013).
- **The screens:** the terminal panel (`features/workbench/panels/terminal_pane.dart`: tabs, the extra-keys row, Copy and Paste, Maximize, End all), the Run panel (`run_panel.dart`), the status strip's run chip, and Settings → *Save before running*. Settings → Linux runtime says what the runtime can run, and why native addons can't be built.
- **The edge holds:** Dart names a project's folder or a copy, never a path, and a program by name; the host resolves, checks, bounds and ends everything (SECURITY.md §2.2).

### 2.12 As built in Phase 6 (language intelligence)

- **The service** (`LspService` in `services/contracts.dart`, implemented by the Pigeon client `services/lsp/native/pigeon_lsp_service.dart`, API `pigeons/lsp_api.dart`): start a server by its id in a workspace named by a project or a copy, never a path; send whole JSON-RPC messages, each answered once it is written; stop; list the servers that run, with their memory; and the servers' messages and exits as streams. `FakeLspService` reports no host, so tests and other platforms show no server chip.
- **The clients** (`application/lsp/language_client.dart`, `lsp_connection.dart`), one per server: JSON-RPC 2.0 with a timeout per request and cancellation, the handshake, documents synced incrementally from the editor's change sets, the restart backoff, the idle stop, and since W7 the watch for a server silent 30 s (LSP_ARCHITECTURE.md §4). Time comes only through `LspClock`, so the tests move it by hand. Pure models and conversions live in `core/lsp/`: URIs, text sync, globs, answers, workspace edits.
- **The controller** (`application/lsp/lsp_controller.dart`): the open workspace's servers, for the languages turned on in Settings → Editor, once the runtime is ready; a folder through its copy (ADR-0013). It feeds the clients from `DocumentController` and `EditorHost`, and the status strip's chip from their states. A language is *analyzable* while its server runs (`core/editor/capabilities.dart`).
- **The features** (`application/lsp/lsp_features.dart`, `rename.dart`): the editor page's requests answered through the servers (completion, documentation, hover, definition, a rename's check), diagnostics to the page, the problems chip and the *Problems* sheet, and a rename applied all or nothing.
- **The screens:** the status strip's server and problems chips, the Problems sheet (`features/workbench/problems_sheet.dart`), the rename dialog (`rename_dialog.dart`), the read-only sheet for a server's own files (`library_file_sheet.dart`), Settings → Editor's servers, and the servers in Settings → Linux runtime (`features/settings/language_servers_section.dart`).
- **The edge holds:** Dart names a workspace and a server, never a path or a program; the host installs, verifies, bounds and ends the servers (SECURITY.md §2.3).

### 2.13 As built in Phase 7 (Git and source control)

- **The service** (`GitService` in `services/contracts.dart`, implemented by `services/git/host_git_service.dart` over the Pigeon `GitHost`, API `pigeons/git_api.dart`): status, stage, unstage, discard, commit, log, a commit's files, a file at a revision, branches, switch, merge and its abort, init, and the remotes — clone, fetch, pull, push — each a fixed operation the Kotlin host allows, in a project named by its folder. The fake (`FakeGitService`) keeps a repository in memory with the same contract, so widget tests and other platforms need no device.
- **The meaning** (`core/git/`): the parsers of porcelain v2, `log`, `for-each-ref` and `diff-tree`, the URL rules, and git's words read into `GitProblem`s. Nothing here runs anything; everything is tested against real output (TESTING §1.7).
- **The controller** (`application/git/git_controller.dart`): the open workspace's repository state, one status at a time, changes queued, a refresh after each operation, each save, the watcher's batches, a change in `.git` whoever made it, and resume. `git_panel_controller.dart` holds the panel's own reads (branches, the last 100 commits, a commit's files, the identity), `git_file_states.dart` the explorer's colours, and `git_diff_controller.dart` what a file is compared with (GIT_ARCHITECTURE §3.4).
- **The screens:** the *Source control* panel (`features/workbench/panels/git_panel.dart`), the status strip's branch chip, Home → *Clone repository*, the credential prompts above every screen (`features/git/credential_prompts.dart`), and Settings → Source control (the identity, the accounts, the SSH key).
- **The secret stays below Dart:** the app asks the user and shows what is kept; Kotlin seals it under a Keystore key and hands it to git through git's own credential helper on that run's FIFOs (§4's table, SECURITY §2.4, GIT_ARCHITECTURE §2.4).

## 3. Android host structure

```
app/android/
├── app/src/main/kotlin/dev/codeforge/host/
│   ├── MainActivity.kt          # FlutterActivity + channel registration only
│   ├── RuntimeHost.kt           # owns SealedInstaller lifecycle, ExecAudit at startup
│   ├── SessionRegistry.kt       # PTY/process sessions, lifecycle, termination
│   ├── StorageBroker.kt         # SAF + app-private paths, workspace scoping
│   ├── WebViewHost.kt           # asset loader, CSP, bridge validation
│   └── channels/                # Pigeon impls, EventChannel producers
├── (Phase 4) vendored modules under native/:
│   sealed-runtime/  runtime-core/ (t1's harness-core subset; no Termux terminal modules, ADR-0011)
└── pack_buildtools/             # Play Feature Delivery module (Phase 4/10)
```

As built (Phase 2): the package is `dev.codeforge.app`, and `MainActivity.kt` registers one channel, `dev.codeforge/paths` (§2.5). The other files above arrive with their phases.

As built (Phase 3), in `app/android/app/src/main/kotlin/dev/codeforge/app/`:
- `MainActivity.kt` registers three small MethodChannels: `dev.codeforge/paths` (the app's folder, and since Phase 3 the folder Android never backs up, for the logs), `dev.codeforge/keyboard` (Phase 2 W6) and `dev.codeforge/backup` (the Privacy switch). It also sets up the storage broker and answers the folder picker.
- `storage/StorageBroker.kt` implements the Pigeon `StorageApi` (`app/pigeons/storage_api.dart`; CI generates `StorageApi.g.kt` and the Dart client): the folder picker (`ACTION_OPEN_DOCUMENT_TREE`) and its grants, the create-document picker for saving logs, and change notices, which return through the `StorageEvents` Flutter API. `DocumentOps.kt` carries out the operations over `DocumentsContract` through a `DocumentBackend` (`ResolverBackend.kt` in the app, a fake provider in the JVM tests). `StoragePaths.kt` resolves and scopes paths, `StorageErrors.kt` words failures, and `FolderWatches.kt` keeps a watched folder's children query open for the provider's notices.
- `CodeForgeBackupAgent.kt`, `BackupPolicy.kt` and `BackupSwitch.kt` (ADR-0012).
- 44 JVM tests in CI (`:app:testDebugUnitTest`): the backup agent's choice, the broker's names, path resolution and scoping, its operations over the fake provider, and capped reads. `FolderWatches.kt` has none, since it needs a real provider; the gate's `watch` group runs it.
- The editor's WebView is hosted by `webview_flutter`, so there is no `WebViewHost.kt` so far.

As built (Phase 4), beside those:
- **`runtime/`** (W3–W5, RUNTIME_INTEGRATION.md §3): `RuntimeHost.kt` implements the Pigeon `RuntimeApi` over the process's one `RuntimeHub`, which owns the state and a worker thread. `SealedRuntime.kt` installs the payload through the vendored kernel's `SealedInstaller.install` (since W7, with CodeForge's recorded patch; native/PROVENANCE.md), from the APK's assets (`PayloadSource.kt`), and runs `ExecAudit` at every start. `RuntimeCommands.kt` makes the command side once per process: `RuntimeEnvironment.kt`, `SessionRegistry.kt` (each command a session, ended with its whole process group), `CommandRunner.kt` (through `libcodeforge-spawn.so`, with a time limit and an output cap) and `Toolchain.kt` (the probes).
- **`search/`** (W6, §2.9): `SearchHost.kt` implements the Pigeon `SearchApi`: ripgrep from the runtime for projects (`RipgrepSearch.kt`, which reads its JSON with `MiniJson.kt`), and CodeForge's own scan for folders and while the runtime is not ready (`TextScan.kt`, over the app's files or the storage broker's).
- **The vendored modules** (W2): `native/sealed-runtime/` and `native/runtime-core/`, built as Gradle modules of the app, with their own JVM tests.
- **138 JVM tests** in CI at Phase 4's end (`:app:testDebugUnitTest`, CI 44297145654), and the kernel's 23 (`:native:sealed-runtime:test`). The instrumented tests (`src/androidTest/`) run on the gate's emulators and in Test Lab (TESTING.md §1.4).

As built (Phase 5), beside those:
- **The terminal** (W2–W5, TERMINAL_ARCHITECTURE.md §1 and §4): in `runtime/`, `Terminals.kt` starts sessions and `TerminalSession.kt` runs each through the launcher's terminal mode (a PTY, ADR-0014), with `SessionRegistry.kt`, `SessionLimits.kt` and `SessionLedger.kt` (the tombstones); in `terminal/`, `TerminalHost.kt` implements the Pigeon `TerminalApi` and `SessionService.kt` is the foreground service that runs while any session does.
- **The language servers** (Phase 6 W2 and W3, LSP_ARCHITECTURE.md): in `runtime/`, `LanguageServers.kt` installs a server from the APK's archive when it is first asked for, verifying every file, `LspHost.kt` runs each server through the launcher with stdin open, and `LspFraming.kt` frames its messages; in `lsp/`, `LanguageServerHost.kt` implements the Pigeon `LspApi`. Dart's client is `application/lsp/` since W4, over `LspService` (its Pigeon client in `services/lsp/native/`). Since W5 `application/lsp/lsp_features.dart` answers the editor page's language requests and shows the servers' diagnostics, and `rename.dart` applies a rename all or nothing.
- **Git** (Phase 7 W2 to W6, GIT_ARCHITECTURE.md): in `git/`, `GitCommands.kt` lists what may run and with which settings, `GitRunner.kt` runs it in a project named by its folder, and `GitHost.kt` implements the Pigeon `GitApi`. Since W3, `CredentialChannel.kt` gives each remote run two FIFOs of its own, `CredentialBroker.kt` answers git's helper and ssh's askpass on them, `CredentialStore.kt` seals what is remembered under an Android Keystore key, and `SshKeys.kt` makes CodeForge's ed25519 key with the runtime's `ssh-keygen`. Dart's `HostGitService` (`services/git/`) gives the commands their meaning, `core/git/` reads their output, and `application/git/` keeps the open project's state, the panel's reads, the explorer's colours and the diffs.
- **`webview/PagePorts.kt`** (W6, TERMINAL_ARCHITECTURE.md §2.2): the terminal page's MessagePort, the native half of `lib/services/editor/page_port.dart` on the MethodChannel `dev.codeforge/page_port`. It is a Flutter plugin of the app's own, which `MainActivity.kt` adds to the engine (and removes with it), because webview_flutter_android hands out its WebViews to native code only through a plugin binding (`WebViewFlutterAndroidExternalApi.getWebView`).
- **The manifest's `io.flutter.embedding.android.EnableHcpp`** (W6, the owner's decision): the engine composes every platform view, the editor's and the terminal's WebViews, with Hybrid Composition++ (SurfaceControl) on Android 14 and later with Impeller on Vulkan, and with Flutter's texture layer elsewhere.

The host is a **thin orchestration layer**: it contains no provisioning logic of its own — that lives in the vendored, JVM-tested modules. `harness-core`'s rule carries over: *UI never contains provisioning logic; provisioning never contains UI.*

## 4. Data architecture

| Data | Store | Introduced | Notes |
|---|---|---|---|
| App settings (theme, font, keymap) | shared_preferences | Phase 1 | typed wrapper, schema version key |
| Workspace registry, tabs, layout, sessions | **Drift (SQLite)** | Phase 2 | versioned schema, migrations tested; one DB per app, workspace-scoped rows |
| Editor buffers (crash-safe) | **Drift (SQLite)**: a snapshot and an append-only change log per unsaved document | Phase 2 (W5) | hot-exit journal; ADR-0008 amendment, EDITOR_ARCHITECTURE.md §7 |
| Runtime state (installed payload manifest, markers) | files in runtime root (t1 layout) | Phase 4 | dpkg/manifest is source of truth, mirrored into RuntimeService. *As built (W3): the runtime under `<filesDir>/coding-harness/` (t1's `HarnessPaths`), and CodeForge's install marker beside it in `codeforge/installed.properties`, with the installed manifest and the last start audit. A start is warm only when the marker names this APK's ABI and payload identity; the marker is written last* |
| Credentials (Git tokens, SSH keys) | Android Keystore-backed encrypted store | **built in Phase 7 W3** (`android/…/git/CredentialStore.kt`; GIT_ARCHITECTURE §2.4, SECURITY §2.4) | AES-256-GCM under a Keystore key that never leaves the device, bound to the entry's host and user; one app-private file that backup leaves out; never in plain prefs, never logged, and never an argument or a variable: git and ssh are answered on the run's own FIFOs |
| Extension manifests/permissions | Drift + files | Phase 8 | signed manifest hash, explicit grants |

As built (W4): workspace files live in `<filesDir>/workspaces/demo`. As built (W5): open tabs, the active tab, each tab's cursor and scroll, and the journal of unsaved text live in `<filesDir>/codeforge.sqlite` (schema v1, §2.6). The shell envelope keeps the route, layout and terminal state. Since Phase 3: projects live in `<filesDir>/workspaces/<name>`, one folder each, and folders from shared storage are reached through the storage broker (W2, SECURITY §4.1). Schema v2 (W3, ADR-0008) adds each workspace's kind and place, which Home's recents show, and each workspace's explorer view. The shell envelope also names the open workspace. The log files live in `<no-backup files>/logs/`, which Android never backs up (§2.8).

Backward compatibility rule (spec §12.19): every schema change ships a migration + a migration test; workspace data written by version N must open in N+1.

## 5. Adaptive workbench model

One `WorkbenchLayout` value drives everything; breakpoints: **compact < 600 dp**, **medium 600–840 dp**, **expanded > 840 dp**.

| Form factor | Layout |
|---|---|
| Phone portrait (compact) | Editor-first. Bottom activity bar (5 destinations + overflow). Explorer as full-height sheet. Terminal as bottom sheet (peek → half → full). Floating symbol toolbar above IME. |
| Phone landscape (compact height) | Icon rail left, editor center, terminal collapsible bottom panel, tab strip scrolls. |
| Tablet (medium/expanded) | Persistent explorer sidebar, editor group center, integrated terminal panel, resizable dividers; optional minimap; multi-editor groups from Phase 9. |

Layout state (panel sizes, active activity, sheet positions) is part of workspace state restoration. A hardware keyboard puts the symbol toolbar away while the soft keyboard is down; if the soft keyboard comes up beside it, the toolbar comes back with it (W6). Desktop-style shortcuts work while the editor has the focus.

## 6. Threading & lifecycle

- Flutter UI: main isolate. Heavy pure-Dart work (search indexing of small trees, diffing) in isolates; **all process I/O in Kotlin** (bounded thread pools), streamed to Dart via EventChannels with backpressure (coalesced chunks, max event rate).
- Runtime child processes owned by `SessionRegistry`; foreground-service notification while sessions run (Phase 4+); all children killed on workspace close/app task removal unless user opts into persistence; no orphaned processes (process-group kill, verified by tests). *As built in Phase 5: terminal sessions outlive a workspace switch (each tab keeps its workspace, and a link from another workspace's terminal is refused) and the app's activity: the foreground service `SessionService` keeps them while any runs, and its notification's End all ends them all. Nothing ends them when the app's task is removed; what a phone does then is not measured (PHASE_5_PHONE_CHECKLIST §6). Ending a session or End all leaves no process (TERMINAL_ARCHITECTURE §1.5, §4).*
- WebViews: created lazily, one editor WebView reused across tabs (CM6 states swapped), destroyed on background memory pressure with state persisted first. *As built in Phase 5: a second WebView, the terminal's, holds one xterm.js instance per session (TERMINAL_ARCHITECTURE §2.1). Since W6 both are composed by Hybrid Composition++ on Android 14 and later with Impeller on Vulkan, and through Flutter's texture layer elsewhere. In the background every terminal view lets go, and the host's buffers draw them again on return (TERMINAL_ARCHITECTURE §4).* *As built in Phase 2: one editor WebView, reused across tabs. It is not destroyed under memory pressure. If Android kills its renderer, the app process ends with it (webview_flutter_android 4.14.1 has no `onRenderProcessGone`), and the journal restores unsaved text on the next start (§2.6).*

## 7. What Phase 1 builds vs. later

Phase 1 ships the **entire UI skeleton with fake services** — every screen navigable, every layout adaptive, theme system real, zero native runtime. Service interfaces are defined in Phase 1 so Phases 2–7 swap fakes for real implementations without touching presentation code. This is the dependency-inversion payoff: the risky native work proceeds in parallel with zero UI churn.

**Phase 2** swapped in the first real implementations:
- the `dart:io` `FileService` (§2.5);
- the WebView `EditorSurface`, with CodeMirror 6 behind protocol v1 (EDITOR_ARCHITECTURE.md);
- the Drift session store with the hot-exit journal (§2.6).

The workbench's demo code view gave way to the real editor pane. Features still reach files only through controllers, and the import lint enforces it. The exit report is [PHASE_2_REPORT.md](phases/PHASE_2_REPORT.md).

**Phase 3** added the workspace layer: projects in the app's storage, folders through the storage broker, outside changes and the logs (§2.8). Its report is [PHASE_3_REPORT.md](phases/PHASE_3_REPORT.md).

**Phase 4** swapped in the runtime: the fake runtime service gave way to the Pigeon client of the sealed runtime's host (§2.10, §3), and search across files arrived with its two engines (§2.9). The terminal and Git services are still fakes, for Phases 5 and 7. The exit report is [PHASE_4_REPORT.md](phases/PHASE_4_REPORT.md).

**Phase 5** swapped in the terminal: the Pigeon client of the host's terminal sessions, the xterm.js page in its own WebView, and *Run* on top of them (§2.11, §3). The Git service is still a fake, for Phase 7. There was no LSP service yet, real or fake. The exit report is [PHASE_5_REPORT.md](phases/PHASE_5_REPORT.md).

**Phase 6** added the language servers: `LspService` with its Pigeon client and an honest fake, the Kotlin host that installs and runs Pyright and the TypeScript server under the sealed runtime's node, Dart's clients, and the editor's completion, diagnostics, hover, definition and rename (§2.12, §3; LSP_ARCHITECTURE.md). The Git service is still a fake, for Phase 7. The exit report is [PHASE_6_REPORT.md](phases/PHASE_6_REPORT.md).

**Phase 7** swapped in the last fake: `GitService` is the sealed runtime's own git behind a Kotlin host, with the credential store in the Android Keystore, the *Source control* panel, the explorer's colours and the diffs in the editor (§2.13, §3, §4; GIT_ARCHITECTURE.md). The exit report is [PHASE_7_REPORT.md](phases/PHASE_7_REPORT.md).
