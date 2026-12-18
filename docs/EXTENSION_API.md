# Extension API

**Status:** **v1, written in Phase 8 W1 (2026-11-29); §2, §3 and §8 are as built in W2 and W4, §4.1 in W3** from the spike's measurements and [ADR-0017](adr/0017-extension-host.md), which chose where an extension's code runs. This replaces the Phase 0 seed. The parts still open are marked **open (W…)** or **owner (§10)**, and each names where it is settled: [PHASE_8_PLAN.md](phases/PHASE_8_PLAN.md). The package, the manifest, the installer and the register are built (W2); the Tier 0 files and the gate that reads them at install are built (W3), and they apply without a restart (W3). W4 adds the screen the user does all of it from and the boundary it runs over (§8.1).

**Read with:** [SECURITY.md](SECURITY.md) §1 and §5 (what is isolated and what is not), [ARCHITECTURE.md](ARCHITECTURE.md), [UI_DESIGN_SYSTEM.md](UI_DESIGN_SYSTEM.md) (the tokens a theme replaces), [EDITOR_ARCHITECTURE.md](EDITOR_ARCHITECTURE.md) (the page a snippet or a language reaches), [ADR-0015](adr/0015-language-servers.md) (the host pattern this reuses).

---

## 1. Model

Extensions are **declarative-first, code-second**.

- **Tier 0 — no code.** Themes, file-icon sets, snippets, language definitions (tokens, comment and bracket rules), keymap presets. JSON and assets, read at install. Nothing executes, so nothing can misbehave beyond looking wrong — and a theme that would look wrong is refused (§4.1).
- **Tier 1 — scoped code.** Commands, workspace tools, editor decorations, one view. JavaScript, run in a **node process of its own** under the sealed runtime (ADR-0017), reaching the app only through the bridged API of §5 — no filesystem of its own, no process spawn, no network, unless a permission says so and the user granted it.

**Not a goal for v1:** VS Code Marketplace compatibility, in binary or in API (spec §6.8). A manifest-subset mapping may grow later; it is not promised.

## 2. The package

A `.cfext` file is a zip holding `extension.json`, the assets it contributes and, for Tier 1, one bundled JavaScript file. **Built in W2** (`android/…/extensions/ExtensionPackage.kt`, `ExtensionInstaller.kt`).

A package arrives from a file picker — from the web, from a chat app, from anywhere. It is not signed and not reviewed, so it is judged **from the zip's central directory, before a byte is inflated**, and the reader parses that directory itself: `java.util.zip` does not expose an entry's unix mode, and the unix mode is where a symlink and an executable bit live.

| Refused | Code |
|---|---|
| not a zip, truncated, Zip64, split, encrypted, a method other than store or deflate | `unreadable` |
| an absolute path, a `..` or `.` or empty segment, a backslash, a control character, a name that is not UTF-8, the same name twice (in any case) | `unsafe` |
| a symbolic link, or any executable bit — an extension's code is JavaScript the host runs, never a file the system executes | `unsafe` |
| a body that disagrees with the directory: an entry listed and not carried, carried and not listed, or not the size the directory claims | `unsafe`, `too_large`, `unreadable` |
| past a cap (below) | `too_large` |
| no `extension.json`, a field this version does not know, a path the manifest names and the package does not carry | `malformed` |
| another `api`, or an `engines.codeforge` this build does not satisfy | `incompatible` |
| no room on the device | `storage` |

| Cap | Value | Why |
|---|---|---|
| the `.cfext` file | 16 MiB | a theme pack is kilobytes; a bundled Tier 1 extension, tens of them |
| entries | 2,000 | Pyright is 5,423 files; an extension is not a toolchain |
| one file, unpacked | 8 MiB | the largest honest asset is an icon set |
| everything, unpacked | 32 MiB | and it is enforced **while writing**, so a lying directory buys nothing |
| `extension.json` | 64 KiB | |
| a path | 180 characters, 12 deep | |
| expansion of one entry | 500:1 past 1 MiB | the cheap refusal that happens before inflating; the size caps are what actually bound a bomb |

**Install is atomic.** Files are written into `codeforge/extensions/.staging-<id>-<ms>/`, the marker is written last, and the folder is renamed into place; an upgrade moves the old copy to `.old-…` and deletes it only after the rename. So after any call an extension is **whole at its place or not there at all**, a failed upgrade leaves the working version working, and `sweep()` removes what an interrupted install left. Uninstall renames the folder aside and then deletes it, so it disappears at once.

**Installing is not enabling.** A package arrives `disabled` with no permissions granted, whatever its manifest asks for (§9).

## 3. The manifest

```json
{
  "id": "forge.python-snippets",
  "version": "1.0.0",
  "api": "1",
  "displayName": "Python Snippets",
  "description": "Snippets for Python, and a command to run the open file.",
  "publisher": "forge",
  "engines": { "codeforge": ">=0.1" },
  "main": "extension.js",
  "contributes": {
    "themes": [],
    "snippets": [{ "language": "python", "path": "snippets.json" }],
    "commands": [{ "id": "py.runFile", "title": "Run Python File", "category": "Python" }],
    "languages": [], "fileIcons": [], "keymaps": [], "views": []
  },
  "permissions": ["workspace.read"],
  "activationEvents": ["onLanguage:python", "onCommand:py.runFile"]
}
```

| Field | Rule |
|---|---|
| `id` | reverse-DNS, lower case, at most 64 characters, and it **begins with `publisher.`** |
| `version` | SemVer, a pre-release tail allowed (`1.0.0-beta.1`) |
| `api` | exactly `"1"`; anything else is `incompatible`, not malformed |
| `displayName`, `description` | present, 60 and 200 characters, no control characters |
| `publisher` | lower case, as in the id |
| `engines.codeforge` | `>=x.y[.z]`, compared **by number** (`>=0.9` is satisfied by `0.10.0`) |
| `main` | a plain relative path, and only when something contributed runs code |
| `contributes` | at least one of the seven groups, at most 64 entries each, every `path` plain and relative and carried by the package |
| `permissions` | a subset of `workspace.read`, `workspace.write`, `editor.write`; each asked for once |
| `activationEvents` | `onStartupFinished`, `onCommand:<an id this package contributes>`, `onLanguage:<id>` — and a package that runs code must name at least one, or it could never start |

Unknown fields are refused, not ignored, at every level: the manifest, `engines`, `contributes` and each contribution. A package built for a later API does not half-install.

**Validation runs twice, on purpose.** Kotlin (`extensions/ExtensionManifest.kt`) decides whether a `.cfext` may be unpacked at all; Dart (`core/extensions/extension_manifest.dart`) decides what an installed extension may contribute to the app it is now part of — the folder on disk could have been left in any state by an interrupted upgrade or an inquisitive user. `test/core/extension_manifest_test.dart` reads the Kotlin source and holds the two vocabularies equal: the API version, the permissions, the problem codes and the manifest's fields.

## 4. What an extension may contribute

### 4.1 Tier 0

**The files are as built in W3** (`android/…/extensions/ExtensionTheme.kt`, `Tier0Content.kt`; `lib/core/extensions/extension_theme.dart`, `extension_tier0.dart`), and **all five are live**: a theme paints the app and the editor page the moment it is chosen, icons dress the explorer, and the snippets, keys and languages reach the editor as the extension is switched on or off — no restart anywhere (`design_system/theme/extension_palette.dart`, `application/extension_contributions_controller.dart`, EDITOR_ARCHITECTURE §12).

| Contribution | What it becomes | Refused at install when |
|---|---|---|
| `themes` | a `CfColors` set, which the editor page receives as its palette through the one path the app already uses (`editor_appearance.dart`) | any of the 36 text-on-surface pairs is below 4.5:1, as CI checks the app's own (UI_DESIGN_SYSTEM §8); the failing pair and its ratio are named |
| `fileIcons` | whole names and extensions mapped onto the glyph set, or onto a PNG the package carries | a glyph the app does not draw, an asset that is missing, is not a PNG, or is over 64 KiB, or an icon nothing uses |
| `snippets` | completions for a language id, beside the language server's and never above them | the language is neither one the app has nor one this package contributes; a prefix twice; a body field that is numbered rather than named |
| `keymaps` | other keys for existing `appShortcuts` and `editorCommands` | a key the system owns, a command this app does not have, modifiers out of order, or a bare letter that would fire while typing |
| `languages` | a JSON token specification compiled in the page into a CodeMirror `StreamLanguage` — no grammar code ships | an id the editor already has, a "keyword" that is not one word, a definition that would colour nothing |

**Every one of these files is read at install**, while the package is still in a staging folder: `Tier0.check` runs between unpacking and the marker, so a package whose theme is unreadable or whose keymap takes Escape is refused whole and leaves nothing behind (§2). An extension on the disk is one whose every file this build has already parsed — the user never switches one on and watches it fail. Dart reads them again when it loads the extension, because a folder on a device is still a folder on a device.

Tier 0 needs no host process: enabling, disabling and uninstalling take effect at once and survive a restart.

#### Two rules hold across all five

- **No package ever hands us a pattern.** A language definition is lists of literal words and literal delimiters; a snippet body uses the editor's own fields. Compiling a stranger's regular expression in the editor page would put a catastrophic backtrack one keystroke away from the user's text, and no amount of reviewing packages would find it. The cost — a language whose tokens need context (a here-document, a nested template) cannot be described here — is a **limitation, written down**; such a language wants a real grammar, which Tier 0 does not have and v1 does not ship.
- **An unknown field is a refusal**, exactly as in the manifest (§3), and for the same reason: a file written for a later schema must not half-apply. Every file begins with `"schema": 1`; a later number is `incompatible`, not `malformed`, so the app can say *this needs a newer CodeForge* rather than *this is broken*. A contrast failure is reported as `malformed` — the vocabulary of §2 stayed closed in W3 — with the whole story in the message.

#### A theme

```json
{
  "schema": 1,
  "name": "Midnight",
  "dark": true,
  "colors": { "surfaceBase": "#0F1115", "textPrimary": "#E8EAF0", "…": "…" }
}
```

`colors` sets **all 23 fields of `CfColors`**, no more and no less, each `#RRGGBB` or `#RRGGBBAA` (alpha last, as CSS writes it and as the app writes it to the editor page). `dark` must agree with the manifest's. The gate measures seven foregrounds (`textPrimary`, `textSecondary`, `accentEmber`, `success`, `warning`, `danger`, `info`) on all four surfaces, the seven `syntax*` colours on the editor's sunken surface, and `onAccent` on `accentEmber`: 36 pairs, each at 4.5:1. `textDisabled`, the two borders and `accentEmberSoft` are set but not measured — WCAG exempts disabled controls and holds non-text contrast to a lower bar.

Two rules are **stricter than the app's own test**, on purpose. A surface must be opaque, because a package cannot know what would be behind a see-through one and the measured ratio would be a guess. And a translucent foreground is measured composited over the surface, which is what the eye gets: `#FFFFFF20` on a near-black editor scores 1.3:1, not 19:1.

The fixture the installer's own tests install is CodeForge's dark palette. If a change to our colours would fail this gate, those tests go red beside `contrast_test.dart` — there is no second, kinder threshold for the app's own themes.

**How it reaches the screen.** The theme becomes a `CfColors`, the object every surface, every piece of text and the editor page already take their colours from, and the root widget rebuilds: there is no second path and nothing to reload. A contributed theme is offered in Settings → Appearance, under *From an extension*; it fixes the app to its own brightness, and choosing Dark, Light or System is choosing CodeForge's own colours again. The chosen theme is remembered as `<extension id>/<theme id>`; if the extension is switched off or removed, the app paints with its own and keeps the choice for when it comes back.

#### Snippets

```json
{
  "schema": 1,
  "snippets": [
    { "prefix": "def", "label": "function", "description": "…",
      "body": ["def ${name}(${arguments}):", "\t${body}"] }
  ]
}
```

The body's only syntax is the editor's own: `${name}` is a field, `${}` an unnamed one, and a backslash before a dollar is a dollar. **TextMate's numbered `${1:name}` is refused**, with that explanation: CodeMirror visits fields in the order they are written, so a file that numbered them would be visited in an order it did not ask for, and silently reinterpreting it would be worse than saying no. At most 200 snippets, 12 fields each, 64 lines of 200 characters.

#### A keymap

```json
{ "schema": 1, "bindings": [{ "key": "Mod-Alt-s", "command": "save" }] }
```

`command` is one of the editor protocol's own `appShortcuts` or `editorCommands`, so **a keymap adds no behaviour** — the worst it can do is move something the user could already do. `focus` and `blur` are not keys: they are how the host moves focus into and out of the page, and a keymap that could take them could take the keyboard. `key` is modifiers in the order `Mod-Ctrl-Alt-Shift-Meta`, each at most once (`Mod` *is* `Ctrl` here, so both is a mistake), then one key: a lower-case character, `F1`–`F12`, or a named key. A key with no modifier is refused unless it is a function key, or it would fire while typing. The system's own — `Escape`, `Tab`, `Enter`, `Backspace`, `Delete`, and the clipboard and undo keys — may not be bound at all: a user who rebinds Escape cannot get out of the dialog that would let them change it back. A binding that *collides with one of the app's defaults* is not refused here; it is shown to the user rather than silently won.

#### A file-icon set

```json
{
  "schema": 1,
  "icons": { "vue": { "asset": "icons/vue.png" }, "settings": { "glyph": "config" } },
  "names": { "Dockerfile": "settings" },
  "extensions": { "vue": "vue" }
}
```

The table is indirect on purpose: `icons` says what an icon *is* once, and `names` and `extensions` point at it, so a set that dresses forty extensions in one glyph says the glyph once and cannot disagree with itself about it. An icon is **one** `glyph` (a name the app already draws) or **one** `asset` (a relative `.png` the package carries, at most 64 KiB) — never both, never neither, and never one nothing uses. Whole names win over extensions, as the app's own glyphs do; extensions are written without their dot.

#### A simple language

```json
{
  "schema": 1, "name": "toml", "lineComment": "#",
  "keywords": ["true", "false"],
  "strings": [{ "start": "\"", "end": "\"", "escape": "\\" }],
  "brackets": ["[]", "{}"],
  "indent": { "unit": 2, "increase": ["["], "decrease": ["]"] }
}
```

Also `types`, `constants`, `operators`, `blockComment`, `numbers`, `identifiers`, `caseInsensitive`. Words are literal and single (at most 512 of them, 40 characters each); delimiters are 1 to 4 characters with no spaces. The id may not be one the editor already has, and the file's `name` must be the id the manifest gave it. A definition that would colour nothing — no keywords, no strings, no comments, no numbers — is refused rather than installed as a no-op.

**Per-kind size caps**, well under the package's own 8 MiB per file: a theme 128 KiB, a keymap 64 KiB, an icon set 128 KiB, snippets and a language 256 KiB each, one icon asset 64 KiB.

#### How they reach the editor

The three the editor holds — snippets, keys and languages — travel together in one protocol message, `editor.contributions`, which carries **all of them every time**: switching an extension off is the same message with less in it, and three empty lists forget everything. The page is told before any document is opened, and again whenever the WebView restarts, so a file can be opened under a language only that message carries. Nothing of the package travels: no path, no file, no pattern — the app sends the parsed result, and the page's validator holds it to the same caps the installer did (EDITOR_ARCHITECTURE §12).

What each becomes there: a snippet is a completion **below** the language server's, never above; a binding is installed above the editor's own keys and runs a command the app already has; a language is compiled in the page into a CodeMirror `StreamLanguage` from the literal lists, and coloured by whatever theme is on.

A contributed language is offered only for a file **the editor has no language of its own for** and that is not held as plain text for its size, matched on the file's last extension. It travels as `<extension id>/<language id>` beside an unchanged `plaintext`, so a page that does not know the key shows the file as plain text rather than nothing. The status strip names it — *toml*, and *TOML, coloured by an extension* under a press — so the user can see which part of the app is colouring their file.

### 4.2 Tier 1

`commands` (into the app's own registry, so an extension's command is in the palette and nowhere else special), `views` (at most one, in the panel it declares), editor decorations, and the API of §5.

## 5. The API an extension may call

The surface is closed: what is not listed does not exist. The v1 set is decided in [ADR-0017](adr/0017-extension-host.md) (W5, 2026-11-05); anything else needs a new ADR (PHASE_8_PLAN line 233).

| Call | What it does | Permission |
|---|---|---|
| `commands.register(id, handler)` / `commands.execute(id)` | Registering happens while the extension activates, and the command appears in the palette. `execute` runs one of the extension's own commands. | — (declared in `contributes.commands`) |
| `views.register(id, provider)` | A view declared in `contributes.views` (it needs `main`). Its provider answers `{lines}`: up to 200 lines of up to 300 characters, which the app draws read-only in the view's panel. | — (declared in `contributes.views`) |
| `ui.notify(message)` / `ui.statusBar(text)` / `ui.quickPick(title, items)` | The app's own feedback, drawn by the app. `quickPick` takes 1 to 50 items and resolves with the chosen value, or null when dismissed. | — |
| `workspace.readFile(path)` / `workspace.list(path)` / `workspace.onChange(glob, handler)` | Inside the open project only, never outside it. `readFile` answers at most 64 KiB of text and refuses a larger file; ranges are deferred until the phone measures them (W5 → G6). `onChange` is registered while the extension activates, and the app confirms the watch before any event reaches the handler. | `workspace.read` |
| `editor.insert(text)` | Into the open document, as one undoable edit. | `editor.write` |
| `editor.selection()` | The active document's selection as the page last reported it: `{anchor, head}`. | — |
| `editor.decorate(ranges)` | Marks ranges of the active document with one of four tones: `highlight`, `note`, `warning`, `error`. An extension never names a colour or a class. Each call replaces that extension's set in the document; an empty list clears it. | — |
| `storage.get(key)` / `storage.set(key, value)` | The extension's own small key-value store; one value is at most 64 KiB. | — |

**Not in v1, and why.** `workspace.writeFile` is the only write into the project, and nothing in PHASE_8_PLAN's W5 list asks for it; it is left out, and `workspace.write` stays reserved in §9 until its own ADR. `terminal.spawn` and `network` are **owner (§10 item 5)**: the agent recommends leaving them out until there is a reason the user can see. Nothing gives an extension a language server, a debugger, a runtime package or native code, in any tier.

**Quotas (ADR-0017), the v1 values.** Per extension: 100 commands, 20 views and 20 file watches. Each request to the host has a time limit, and past it the host is ended with its whole tree: a load 5 s, an activation 10 s, a command, a view or a file event 10 s. The host's whole-tree memory (its PSS) is capped at 256 MiB. Unplanned restarts (a crash, a timeout, the cap) are allowed 3 in 10 minutes; past that the extensions stay off, and the panel says why. These are the first values; the arm64 phone measures them at G6.

**Payloads are the cost, not calls.** W1 measured an empty call at 115 to 681 µs (p50) and one carrying 64 KiB at 1.7 to 5.4 ms (p50, up to 29 ms at p95). Calls take ranges and handles where they can; nothing in this API hands an extension a whole file by default.

## 6. Where the code runs (ADR-0017)

A **node process under the sealed runtime**, started by `libcodeforge-spawn.so` under the session limits, leading a process group of its own, speaking one JSON object per line over stdin and stdout. **One host for every enabled extension**, started on the first activation event and stopped when the last extension that needs it is idle or disabled.

Measured on API 26 to 36 (phase gate `46265775352`): start 138 to 557 ms; ~50 MiB of PSS at rest; 16 MiB of an extension's data costs 16 MiB; a host killed with SIGKILL left nothing of its group; a host that would not stop was ended in 4 to 54 ms; and past its heap cap node ended itself alone while the app went on.

**The permission check is in the app, never in the extension's process.** Every call names its extension, and the host refuses what no grant covers.

### 6.1 The wire protocol, v1 (as built in W5)

The host is `extension-host/` (TypeScript, bundled to one CommonJS file). Its protocol is `extension-host/src/protocol.ts`, mirrored in `app/lib/core/extensions/extension_host_protocol.dart`; both sides run the same fixtures in `extension-host/test/fixtures/protocol/` (18 accepted, 28 refused, each with its code).

- **Transport:** one JSON object per line. stdin and stdout carry the protocol only; the host sends an extension's `console` output to stderr, so a stray log cannot corrupt it.
- **Envelope:** `{"v": 1, "id": <int from 1>, "type", "payload"}`. A request and its `response` share an id; each side numbers its own requests.
- **App to host:** `ext.ping`, `ext.load` (the extension's id and its main file's text), `ext.activate` (runs the file once; its top level registers commands, and the answer lists them), `ext.command`, `ext.unload`.
- **Host to app:** `api.call` for each API call of §5, answered by the app with `response`. The app checks the extension's grant before it answers; the host only checks that a call is well formed, and refuses one that is not before it leaves the process.
- **Refused:** a line over 2 MiB, a version other than 1, a field or type or method this version does not know, an id out of range. Every refusal carries one code from the list in `protocol.ts` (`bad_json`, `bad_envelope`, `unsupported_version`, `unknown_type`, `bad_payload`, `too_large`, and the extension codes).
- **On the wire (v1, ADR-0017):** `ui.notify`, `ui.statusBar`, `ui.quickPick`, `workspace.readFile`, `workspace.list`, `workspace.onChange`, `editor.insert`, `editor.selection`, `editor.decorate`, `storage.get`, `storage.set`. `commands.*` and `views.register` never cross the wire: the host runs them itself. The app-to-host requests are `ext.ping`, `ext.load`, `ext.activate`, `ext.command`, `ext.view` (an extension's view lines), `ext.event` (a file change a watch matched) and `ext.unload`.
- **Kotlin, in the app (`app/android/.../extensions/`):** `ExtensionHostSupervisor` (one thread; answers by id; a request past its limit ends the host with its tree; a whole-tree PSS cap; the restart budget; a call for an extension the host did not load is refused), `ExtensionHostLaunch` (under `libcodeforge-spawn.so`, as the language servers start), and `ExtensionGrantGate` (each call is checked against the app's grants before it is answered; a granted call with no backend is refused as not available).
- **Still to build (the next W5 step):** the Pigeon bridge that carries these requests between Dart and the supervisor, the Dart backend for each method, the grant set pushed from the register to the gate, activation events, the command-registry and view-panel wiring, and putting `extension_host.cjs` into the APK. Until those land nothing in the app runs an extension.

## 7. Isolation, honestly

- **An extension is not sandboxed from the user's data.** Its process runs as the app's own user id (SECURITY §1). The permission system is a policy layer with quotas, not an OS sandbox, and every dialog says so in the user's words.
- **A crash is contained from the IDE, not from other extensions.** One shared host: a crash ends every active extension in it, they are reactivated on demand, and the Extensions panel says what happened with the reason and its log. Per-extension hosts are possible later, at ~50 MiB each.
- **Quotas:** V8's heap limit (stated as what V8 reports, not as the flag's number — W1 measured 160 MiB reported for `--max-old-space-size=64`, against 1,076 to 1,083 MiB uncapped), a timeout per call, and a cap on how often an extension may be restarted. **Memory outside V8's heap is not covered by the flag** — the host's own sampler or a limit set by the launcher is **open (W5)**.
- **A wedged extension is ended with its whole tree**, as every session is.

## 8. Lifecycle

Install (a `.cfext` the user picks through Android's own picker) → validate (§2) → grant (§9) → activate lazily on `onCommand:`, `onLanguage:` or `onStartupFinished` → deactivate on disable, keeping its storage and grants → uninstall, which removes its files, its grants and its state.

**Updates are explicit.** The user installs a new version; nothing updates itself, and a version that asks for more is granted again or not at all.

**What the app remembers** (W2, `services/extensions/extension_register.dart`): per extension, its version, its state (`enabled`, `disabled`, `failed`, `incompatible`), the permissions granted and the last error — behind a versioned envelope beside the settings, written once per change. A register this build cannot read degrades to an empty one: every extension is then simply off, which is the safe end of the mistake, and no file is deleted. A grant for a permission that does not exist is dropped when the register is read; a state this build does not know reads as `disabled`, never as `enabled`.

### 8.1 Where each half lives (W4)

Two owners, and the split is the point:

| | Owns | Where |
|---|---|---|
| the **installer** | the files: unpack, measure, list, delete | Kotlin — `extensions/ExtensionHost.kt` over `ExtensionInstaller.kt` |
| the **app** | the state: on or off, what was granted, what failed last | Dart — `services/extensions/extension_register.dart` |

`ExtensionApi` (`pigeons/extension_api.dart`) carries exactly four calls — `installed`, `inspect`, `install`, `remove` — and **nothing about enabling or granting ever crosses it**. A package that merely lands on disk can therefore never be running code: the installer has no vocabulary for permission, and the register is written only by the app, in Dart, after the user has answered.

A **manifest crosses as its own `extension.json` text**, not as a mirrored message. Each language already has a reader (§3) and a third copy of the schema could only drift from both; what the message adds is what the install measured — the folder, the file count, the bytes, the moment.

`HostExtensionService` (`services/extensions/host_extension_service.dart`) joins the two, and where they disagree **the files win, because they are what is there**:

- a register line with no package on disk is dropped;
- a package with no line is **off**;
- a version that changed under the app keeps its grants only when the new version asks for exactly the same permissions — otherwise the user is asked again (§9);
- a line that says `enabled` while a permission is missing reads as **off**, so nothing runs on a permission it does not have;
- an extension that needs a newer CodeForge is still **listed** — it has to be, or it could be neither seen nor removed — as `incompatible`, and an upgrade of the app brings it back **off**, not on.

The file the user picks is copied into the app's cache first (`StorageBroker.pickDocument`, refusing a wrong suffix or an oversized file *before* copying), the installer reads that copy, and deletes it when it is done either way. **No grant to the user's storage is kept.**

## 9. Permissions and the grant

`workspace.read`, `workspace.write`, `editor.write` — and nothing else in v1 (§5). `workspace.write` is reserved: no v1 call needs it, since `workspace.writeFile` is not in v1 (§5). The manifest declares them, the install dialog names each in plain words together with what the app cannot promise, and Settings → Extensions lists and revokes them. Revoking disables what needed it, and says so.

## 10. Distribution and trust

**v1 installs from a file the user already has**, through Android's picker: no download, no catalogue in the app, nothing executed at install. A curated index in this repository — PR-reviewed, hashes pinned, fetched only when the user asks — is designed and **not built** in Phase 8: it touches Play's rule on downloaded executable code and the licence review (**owner (§10 item 3)**; ADR-0010, ADR-0011).

## 11. What a reviewer should check

- No document or dialog says an extension is "securely sandboxed" (SECURITY §1).
- Every API call in §5 has a permission or a reason it needs none, and the check is on the app's side.
- A bad package in the corpus (zip bomb, `..`, symlink, unknown field, wrong `api`, broken digest, a theme failing contrast) is refused with its reason and leaves nothing behind.
- Uninstall leaves no file, no grant and no state; disable keeps both.
- Nothing about enabling or granting crosses the installer's boundary (§8.1), and the file the user picked is gone from the cache afterwards.
