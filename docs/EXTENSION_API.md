# Extension API

**Status:** **v1, written in Phase 8 W1 (2026-11-29); §2, §3 and §8 are as built in W2** from the spike's measurements and [ADR-0017](adr/0017-extension-host.md), which chose where an extension's code runs. This replaces the Phase 0 seed. The parts still open are marked **open (W…)** or **owner (§10)**, and each names where it is settled: [PHASE_8_PLAN.md](phases/PHASE_8_PLAN.md). The package, the manifest, the installer and the register are built (W2); the contributions themselves begin in W3.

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

| Contribution | What it becomes | Checked at install |
|---|---|---|
| `themes` | a `CfColors` set, which the editor page receives as its palette through the one path the app already uses (`editor_appearance.dart`) | every text-on-surface pair at 4.5:1, as CI checks the app's own (UI_DESIGN_SYSTEM §8); a failing pair is named and the theme refused |
| `fileIcons` | names and extensions mapped onto the glyph set, or onto an asset the package carries | the asset's size and format |
| `snippets` | completions for a language id, beside the language server's and never above them | the language id is one the app knows; the prefix and placeholders parse |
| `keymaps` | other keys for existing `APP_SHORTCUTS` and `EDITOR_COMMANDS` | nothing the system owns; a conflict is shown, never silently won |
| `languages` | a JSON token specification compiled in the page into a CodeMirror `StreamLanguage` — no grammar code ships | the specification parses; the cost in the page is measured (**open (W3)**: it lands in W3 or is written down as a limitation) |

Tier 0 needs no host process: enabling, disabling and uninstalling take effect at once and survive a restart.

### 4.2 Tier 1

`commands` (into the app's own registry, so an extension's command is in the palette and nowhere else special), `views` (at most one, in the panel it declares), editor decorations, and the API of §5.

## 5. The API an extension may call

The surface is closed: what is not listed does not exist.

| Call | What it does | Permission |
|---|---|---|
| `commands.register(id, handler)` / `commands.execute(id)` | the command appears in the palette; executing one is the user's act or the extension's own | — (declared in `contributes.commands`) |
| `ui.notify(message)` / `ui.quickPick(items)` / `ui.statusBar(text)` | the app's own feedback, drawn by the app | — |
| `workspace.readFile(path, range?)` / `workspace.list(path)` / `workspace.onChange(glob)` | inside the open project only, never a path outside it | `workspace.read` |
| `workspace.writeFile(path, edits)` | an edit the user can undo, inside the open project | `workspace.write` |
| `editor.insert(edit)` / `editor.selection()` / `editor.decorate(ranges)` | the open document, through the editor's existing protocol | `editor.write` for `insert` |
| `storage.get(key)` / `storage.set(key, value)` | a small key-value store of the extension's own | — |

**Not in v1, and why:** `terminal.spawn` and `network` are **owner (§10 item 5)** — the agent recommends leaving them out until there is a reason the user can see. Nothing gives an extension a language server, a debugger, a runtime package or native code, in any tier.

**Payloads are the cost, not calls.** W1 measured an empty call at 115 to 681 µs (p50) and one carrying 64 KiB at 1.7 to 5.4 ms (p50, up to 29 ms at p95). Calls take ranges and handles; nothing in this API hands an extension a whole file by default.

## 6. Where the code runs (ADR-0017)

A **node process under the sealed runtime**, started by `libcodeforge-spawn.so` under the session limits, leading a process group of its own, speaking one JSON object per line over stdin and stdout. **One host for every enabled extension**, started on the first activation event and stopped when the last extension that needs it is idle or disabled.

Measured on API 26 to 36 (phase gate `46265775352`): start 138 to 557 ms; ~50 MiB of PSS at rest; 16 MiB of an extension's data costs 16 MiB; a host killed with SIGKILL left nothing of its group; a host that would not stop was ended in 4 to 54 ms; and past its heap cap node ended itself alone while the app went on.

**The permission check is in the app, never in the extension's process.** Every call names its extension, and the host refuses what no grant covers.

## 7. Isolation, honestly

- **An extension is not sandboxed from the user's data.** Its process runs as the app's own user id (SECURITY §1). The permission system is a policy layer with quotas, not an OS sandbox, and every dialog says so in the user's words.
- **A crash is contained from the IDE, not from other extensions.** One shared host: a crash ends every active extension in it, they are reactivated on demand, and the Extensions panel says what happened with the reason and its log. Per-extension hosts are possible later, at ~50 MiB each.
- **Quotas:** V8's heap limit (stated as what V8 reports, not as the flag's number — W1 measured 160 MiB reported for `--max-old-space-size=64`, against 1,076 to 1,083 MiB uncapped), a timeout per call, and a cap on how often an extension may be restarted. **Memory outside V8's heap is not covered by the flag** — the host's own sampler or a limit set by the launcher is **open (W5)**.
- **A wedged extension is ended with its whole tree**, as every session is.

## 8. Lifecycle

Install (a `.cfext` the user picks through Android's own picker) → validate (§2) → grant (§9) → activate lazily on `onCommand:`, `onLanguage:` or `onStartupFinished` → deactivate on disable, keeping its storage and grants → uninstall, which removes its files, its grants and its state.

**Updates are explicit.** The user installs a new version; nothing updates itself, and a version that asks for more is granted again or not at all.

**What the app remembers** (W2, `services/extensions/extension_register.dart`): per extension, its version, its state (`enabled`, `disabled`, `failed`, `incompatible`), the permissions granted and the last error — behind a versioned envelope beside the settings, written once per change. A register this build cannot read degrades to an empty one: every extension is then simply off, which is the safe end of the mistake, and no file is deleted. A grant for a permission that does not exist is dropped when the register is read; a state this build does not know reads as `disabled`, never as `enabled`.

## 9. Permissions and the grant

`workspace.read`, `workspace.write`, `editor.write` — and nothing else in v1 (§5). The manifest declares them, the install dialog names each in plain words together with what the app cannot promise, and Settings → Extensions lists and revokes them. Revoking disables what needed it, and says so.

## 10. Distribution and trust

**v1 installs from a file the user already has**, through Android's picker: no download, no catalogue in the app, nothing executed at install. A curated index in this repository — PR-reviewed, hashes pinned, fetched only when the user asks — is designed and **not built** in Phase 8: it touches Play's rule on downloaded executable code and the licence review (**owner (§10 item 3)**; ADR-0010, ADR-0011).

## 11. What a reviewer should check

- No document or dialog says an extension is "securely sandboxed" (SECURITY §1).
- Every API call in §5 has a permission or a reason it needs none, and the check is on the app's side.
- A bad package in the corpus (zip bomb, `..`, symlink, unknown field, wrong `api`, broken digest, a theme failing contrast) is refused with its reason and leaves nothing behind.
- Uninstall leaves no file, no grant and no state; disable keeps both.
