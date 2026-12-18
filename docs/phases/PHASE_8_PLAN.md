# Phase 8 Plan — Extensions

**Status:** **W1–W4 done, G1–G3 met — the Tier 0 files, the install gate, all five contributions live without a restart, and now the Extensions screen: what is installed, what each asks for, install from a file, and a grant that can be revoked** (the host is decided: [ADR-0017](../adr/0017-extension-host.md)); proposed, the day Phase 7 was accepted and this plan was proposed, on the owner's "next" · **Spec reference:** §6.8 (extensions), §7 (security: an extension is not an OS sandbox), §9 (performance: measure, never assume) · **Architecture:** [EXTENSION_API.md](../EXTENSION_API.md) (the Phase 0 seed, rewritten here as v1), [ARCHITECTURE.md](../ARCHITECTURE.md), [SECURITY.md](../SECURITY.md) §1 and §5, [UI_DESIGN_SYSTEM.md](../UI_DESIGN_SYSTEM.md) (the tokens a theme would replace), [EDITOR_ARCHITECTURE.md](../EDITOR_ARCHITECTURE.md) (protocol v1), [LSP_ARCHITECTURE.md](../LSP_ARCHITECTURE.md) (the host pattern a code extension would reuse), [ADR-0005](../adr/0005-sealed-runtime.md), [ADR-0010](../adr/0010-distribution.md), [ADR-0011](../adr/0011-license.md) · **Builds on:** Phase 7 ([report](PHASE_7_REPORT.md)), Phase 6's server host, and the sealed runtime since Phase 4

---

## 0. Carried in from Phase 7 and the owner

**From Phase 7** (PHASE_7_REPORT §9.2, §10):
- **Open with the owner, non-blocking:** the phone sessions (Phase 3 to 7 checklists, on Phase 7's exit-gate APK); the first release (the keys and the licence review); Play's account, testers, forms and special-use declaration; what runs the arm64 tests after Test Lab's shutdown on 2027-09-30.
- **Carried faults:** the commit box under ten thousand changes (147.8 s to reach), and the `git` group's one unexplained 30-minute hang, now with a logcat kept for the next time.
- **What the app is made of now:** five real services behind their contracts (files, runtime, terminal, LSP, Git), each with an honest fake; a Kotlin host per boundary; two WebView pages; the sealed runtime with node 26.13.1, python, git 2.56.1 and the rest.

**The ground Phase 8 stands on, verified in the repository while planning (2026-11-29):**
- **The command registry already exists and was built for this.** `core/commands/command_registry.dart`: `CfCommand {id, title, category, onExecute}`, fuzzy search, and a comment from Phase 1 — "later phases contribute commands through the same registry — the palette never hardcodes entries". Eight commands are registered today in `application/commands.dart`.
- **The editor page is already themed from the app's tokens.** `features/workbench/panels/editor_appearance.dart` turns `CfColors` into the page's `Palette` (background, gutter, selection, 7 syntax roles, the diff colours) on every theme change. A theme extension is a new `CfColors`, not a new code path.
- **The page can already do snippets and simple languages without a new dependency:** `@codemirror/autocomplete` 6.20.4 (`snippetCompletion`) and `@codemirror/language` 6.13.1 (`StreamLanguage`) are in the bundle. The ten language ids are a frozen list in `protocol/types.ts`.
- **Icons and glyphs are named, not drawn:** `CfIcons` and `CfFileGlyphs.forName` (20 glyphs, by whole name and by extension).
- **The launcher runs long-lived processes on pipes** with stdin open since Phase 6 (`LspHost`), each its own session and process group, ended with its whole tree, under the limits SECURITY §2.2 measured. An extension host process is one more of those.
- **The WebView pages share one renderer process.** Every phone and emulator run since Phase 5 reports `renderers=1` with the editor and the terminal both open. **A third page would not be crash-isolated from the editor** — W1 measures this rather than assuming it, because ROADMAP's MVP for this phase says *crash-isolated*.
- **The placeholder is the last one.** `panels/placeholder_panels.dart` holds `ExtensionsPanel` alone — "Language packs and tools from a curated, Play-compliant catalog. No arbitrary code downloads. Arrives in Phase 8" — pinned by `later_phases_test.dart`.
- **Room:** the base module is 158.7 MB of Play's 200 MB (79.3 %), leaving 41.3 MB. The editor page is 319.7 KiB gzipped of its 1.5 MiB.
- **What SECURITY already promises** (§1 and §5): an extension runs as the app's own UID, so the permission system is **a policy layer, not an OS sandbox**, and the documents must keep saying so. Declared permissions, an install-time grant, bridged APIs only, and "an extension crash is not an IDE crash".
- **What EXTENSION_API's Phase 0 seed proposed** (to be confirmed or changed with numbers): Tier 0 declarative (themes, icons, snippets, languages, keymaps) and Tier 1 scoped code (commands, decorations, views) in an interpreter — QuickJS named as a *candidate, to be evaluated in this phase*; a `.cfext` zip or a curated index in this repository; no silent updates.

**The owner's standing rules:**
- **Test Lab:** a change goes through plain CI first; only then a separate `[testlab]` commit. Five physical-device tests a day, counted from midnight Pacific.
- **No nightly CI** (2026-11-11): the emulator suite and the runtime gates run in the phase gate, once per work package.
- **CI and the phase gate are one workflow;** a `[phase-gate]` push gives one run.
- **t1's code may be changed,** as recorded patches in `native/patches/`.
- **No public binary before the licence review** (2026-11-18).
- **Owner decisions** (licence, minSdk, distribution keys, and anything that changes what the app may download) are asked, never assumed.

## 1. Objectives

1. **Extensibility that cannot hurt the user.** What an extension may do is declared, granted once by the user, checked at the boundary on every call, and revocable. Nothing arrives behind the user's back.
2. **Tier 0 is worth having on its own:** a theme, a file-icon set, snippets, a keymap and a simple language, all declarative, installed and removed cleanly — useful even if no code ever runs.
3. **Tier 1 code is isolated as well as this app can isolate it,** and honestly described: a process of its own if the measurements allow it, with a memory cap, a call timeout and a crash that disables the extension and never the IDE.
4. **Install is the user's act.** Sideload a package the user already has; whatever catalogue exists is explicit, reviewed and hash-pinned — never a silent download, and never "arbitrary remote code" (Play's rule on downloaded executable code, PHASE_5_PLAN §9).
5. **Measured, like everything else:** activation time, memory per extension, the app's frames while extensions work, and the install's time — on an emulator matrix and a real arm64 phone.

## 2. MVP 8 definition (ROADMAP)

ROADMAP's row: *manifest + permissions; themes/snippets/commands install/remove/disable; invalid rejected; crash-isolated. Key gates: EXTENSION_API.md v1; interpreter choice.*

**In scope:**
- the host spike and ADR-0017 (where an extension's code runs), with EXTENSION_API v1 written from it;
- the package format, the manifest and its validation, install, enable, disable, uninstall, and what survives each;
- Tier 0: themes (the app's and the editor's), file icons, snippets, keymaps, and a simple language definition;
- the Extensions screen: install from a file, the permission grant, the list, each extension's state, errors and logs;
- Tier 1: the extension host, the API surface, activation events, quotas, and failure containment;
- the extension gate on real targets, and the budgets on a phone.

**Out of scope:**
- **VS Code Marketplace compatibility** (spec §6.8 says so explicitly);
- an online marketplace inside the app, ratings, payments or updates in the background;
- extensions that contribute language servers, debuggers or runtimes (Phase 9 and later);
- native code in an extension, under any circumstances;
- extensions on the *terminal's* page, and extension-defined panels beyond the one view Tier 1 may draw.

## 3. Technical implementation (work packages)

### W1 — Where an extension's code runs (1 session) 🔑 first → G1 · **done 2026-11-29, G1 met**

**As built (W1), and the answer: [ADR-0017](../adr/0017-extension-host.md) — a node process under the sealed runtime, one host for all enabled extensions.** The spike is `app/android/app/src/androidTest/kotlin/dev/codeforge/app/extensions/ExtensionHostTest.kt`, four tests, in the runtime legs (API 26, 27, 28, 34, 36) and in Test Lab's phone run; its figures are `ext_*` in `ci-results/runtime-gates/api-*/`, and three are required (`ext_node_cap_cleanup_group_left`, `ext_node_killed_group_left`, `ext_node_runaway_group_left`, each 0: nothing left behind). Candidate (c) is measured as a *floor* — the same message encoded, dispatched and decoded with no process boundary — because no engine is built, and no engine can beat its own floor.

What the five legs said (phase gate **`46265775352`**, commit `5aefe2e1`; every leg `verdict=pass`):

- **(b), the hidden WebView page, fails ROADMAP's "crash-isolated" — measured, not assumed.** Two pages share **one** renderer, and ending that renderer took **both pages** with it on API 34 and 36. Before API 29 WebView cannot even be asked.
- **(c), in-process, is the fastest and the least contained.** Its floor is 14–218 µs at p50 against (a)'s 115–681 µs, so a real process costs **0.1–0.5 ms a call** against a 16.7 ms frame — and a runaway thread **survived `interrupt()` on every target** (6 million spins while "interrupted"); only a cooperative flag stopped it.
- **(a) is contained, everywhere.** SIGKILL to node: reported as signaled, **nothing of its group left**; a host that would not stop: gone in 4–54 ms; past its heap cap: node ended itself alone (SIGABRT) and the app went on. Start 138–557 ms, ~50 MiB PSS at rest, and 16 MiB of extension data costs 16 MiB.
- **The heap cap binds, but not at its own number:** `--max-old-space-size=64` gave a reported V8 limit of **160 MiB**, against **1,076–1,083 MiB** uncapped (a control host started beside it). Memory outside V8's heap is not covered at all — W5 owes a real quota.
- **A correction worth keeping:** the first run (`46262940786`) "allocated" 528 MiB of strings for 5.5 MiB of heap and no resident pages — V8 answered `'x'.repeat(1048576)` with a rope it never flattened. The probe now fills arrays of doubles, which are really there.

**On the phone** (Pixel 8a `akita`, API 34, arm64, profile; Test Lab `46267698122`, `verdict=pass`, one run spent): start **274 ms**, round trip p50 **827 µs**, 64 KiB p50 4.1 ms, idle **49.4 MiB** and **+15.0 MiB** holding 16 MiB, the capped limit **160 MiB** against **1,120 MiB** uncapped, past it signal 6 with nothing left, SIGKILL signaled 9 with nothing left, a runaway ended in **29 ms** — and the same WebView answer: **one renderer, and killing it took both pages**.

Everything after this depends on the answer, and ROADMAP's "crash-isolated" cannot be claimed without numbers.

- **Three candidates, measured on every runtime leg (API 26 to 36) and on Test Lab's Pixel 8a,** in an instrumented test (`ExtensionHostTest`), with no app code built on them yet:
  1. **A node process under the sealed runtime,** as the language servers run (`LspHost`'s pattern, pipes, process group, tree kill): start to first answer, memory at rest and after a load, round-trip of a small call, and what a `kill -9` of it does to the app.
  2. **A hidden WebView page,** as the editor and terminal pages run (`PagePorts`, CSP denying everything): the same four figures, **and the renderer count** — if a third page joins the one renderer the app already has, a crash there takes the editor with it, and the candidate fails ROADMAP's criterion.
  3. **QuickJS in the app's process,** built for the four ABIs as a native library: the same four figures, the APK's growth, and what a runaway script does to the UI thread with an interrupt handler set.
- **A fourth question, cheap to answer:** how much a *Tier-0-only* extension costs — nothing but JSON and assets read at install.
- **The outcome:** ADR-0017 (`adr/0017-extension-host.md`, written in W1) records the choice with the numbers, and **EXTENSION_API.md v1** is rewritten from the Phase 0 seed to match what was chosen. W1's report brings the owner §10's items 2 and 4 with a recommendation.

### W2 — The package, the manifest and installation (2 sessions) → G2 · **done 2026-11-29**

**As built (W2).** Three Kotlin files under `app/android/app/src/main/kotlin/dev/codeforge/app/extensions/` — `ExtensionManifest.kt` (the manifest and the refusal codes), `ExtensionPackage.kt` (the zip, read with suspicion), `ExtensionInstaller.kt` (staging, rename, sweep, remove) — and in Dart `core/extensions/extension_manifest.dart` (the same rules), `core/extensions/extension_state.dart` (state, grants, last error) and `services/extensions/extension_register.dart` (the store). Three deviations from the sketch above, each on purpose:

- **One folder per extension, not per version** (`codeforge/extensions/<id>/`, beside the language servers' `codeforge/lsp/<id>/`, not `<filesDir>/extensions/<id>/<version>/`). Two versions of one extension can never both be installed, so a version in the path would only leave old copies to collect; the atomic replace makes it unnecessary, and "uninstall leaves no file" easier to keep.
- **Three files, not one `Extensions.kt`.** Reading a hostile zip, validating a manifest and renaming folders are three jobs with three test suites; `ExtensionPackage` alone is 400 lines of refusals.
- **The package's SHA-256 is the digest recorded**, not the manifest's: it is what identifies the exact bytes the user installed, and the manifest is already read back from disk and re-validated on every listing.

**The corpus** is `ExtensionPackageTest` (20 hostile archives, each checked three ways: the problem code, the message the user reads, and that *nothing was written*), `ExtensionManifestTest` and `ExtensionInstallerTest` (atomicity: a refused package, a failed extraction, a failed upgrade, a device with no room, an interrupted install, a hand-edited folder). The archives are built byte by byte by `ZipForge` — `ZipOutputStream` cannot write a symlink, an executable bit, the same name twice, or a directory that disagrees with the body, which is exactly what has to be refused. In Dart, `test/core/extension_manifest_test.dart` runs the same rules **and reads the Kotlin source** to hold the two vocabularies equal (the API version, the permissions, the problem codes, the manifest's fields), so they cannot drift apart without a red test; `test/services/extension_register_test.dart` covers the store.

The caps and the full refusal list are now written down in [EXTENSION_API.md](../EXTENSION_API.md) §2, and the manifest's rules, field by field, in §3.

- **The package:** a `.cfext` zip — `extension.json`, assets, and for Tier 1 one bundled JavaScript file. No symbolic links, no absolute or `..` paths, no executable bits, a cap on the entry count, the uncompressed size and the compression ratio (a zip bomb is refused by arithmetic, not by trying).
- **The manifest** (`extension.json`): `id` (reverse-DNS, checked), `version` (SemVer), `api` (the one version this phase speaks), `displayName`, `description`, `publisher`, `engines.codeforge`, `contributes`, `permissions`, `activationEvents`. Validated against a schema in Dart and in Kotlin where each needs it; **unknown fields are refused, not ignored**, so a package built for a later API cannot half-install.
- **Installation** (Kotlin `extensions/Extensions.kt`, the language servers' installer as the model): extract into `<filesDir>/extensions/<id>/<version>/`, every entry checked before it is written, a manifest digest recorded, the whole thing atomic — a staging folder renamed into place, so a stopped install leaves nothing. Uninstall removes the folder, the grants and the state; disable keeps them.
- **The register** (Dart, `services/extensions/`): what is installed, its state (`enabled`, `disabled`, `failed`, `incompatible`), its grants and its last error, in the app's own store, written once per change.
- **The service contract** (`ExtensionService` in `services/contracts.dart`) with an honest fake, as every other service has.

### W3 — Tier 0: themes, icons, snippets, keymaps, simple languages (3 sessions) → G3 · **done**

**As built (W3, first session).** The five Tier 0 file formats, read in both languages, and the gate that reads all of them **at install**: `ExtensionTheme.kt` (the 23 colours and the 36-pair contrast gate) and `Tier0Content.kt` (snippets, keymaps, file-icon sets, simple languages, and `Tier0.check`) in Kotlin; `core/extensions/extension_theme.dart` and `core/extensions/extension_tier0.dart` in Dart. `ExtensionInstaller.install` calls `Tier0.check` between unpacking and the marker, so a package whose theme fails 4.5:1 or whose keymap takes Escape is refused whole and leaves nothing behind. Three decisions worth recording:

- **The gate is at install, not at load.** Data that is wrong is otherwise discovered when the user switches it on, while the app is already repainting. Reading every file while the package is still in staging moves that discovery to the one place where the answer can be "no" and nothing is written. The price is that `Tier0.check` has to know a little of what the page knows; Kotlin copies three vocabularies Dart owns (the bindable commands, the glyph names, the languages the page already highlights) and `extension_tier0_test.dart` holds each equal to its original.
- **`languages` lands in W3** — the open question in EXTENSION_API §4.1 is closed. A definition is lists of literal words and literal delimiters, never a pattern: a stranger's regular expression compiled in the page would put a catastrophic backtrack one keystroke from the user's text. The limitation that follows (a language whose tokens need context cannot be described) is written down in §4.1 rather than paid for in frozen frames.
- **A contrast failure is `malformed`.** W2's problem vocabulary stayed closed; the whole story — the pair, the ratio, the threshold — is in the message, which is what a theme author can act on.

The theme gate is deliberately stricter than the app's own test in two places (an opaque surface is required; a translucent foreground is measured composited over the surface), and the fixture the installer tests install is CodeForge's own dark palette, so a change that would refuse our colours goes red here as well as in `contrast_test.dart`.

**The theme is live (W3, second session).** A contributed theme becomes a `CfColors` (`design_system/theme/extension_palette.dart`) and that is the whole of it: the root widget hands `MaterialApp` the two `ThemeData`s and the mode (`application/extension_contributions_controller.dart`), and the editor page follows because `editor_appearance.dart` reads the same `CfColors` it always has. `test/widget/extension_theme_test.dart` pumps the whole app, taps the theme in Settings → Appearance, and reads the page's own `editor.configure` payload before and after. Three decisions:

- **Read synchronously, beside the stores at bootstrap.** An asynchronous load would paint one frame of the default theme at every cold start, which is the flash `providers.dart` was written to avoid. The files are small and in the app's own storage.
- **A contributed theme fixes the mode to its own brightness**, and Dark / Light / System go back to CodeForge's colours. A theme is written for one brightness; leaving the three buttons on while they could do nothing would be worse than saying what they mean.
- **A key naming nothing installed is kept, not cleared.** An extension switched off by mistake, or being upgraded, brings its theme back when it returns.

**Icons and keys (W3, third session).** One resolver, handed down the widget tree by `CfFileIconScope`, answers for the explorer and for Go to File alike, so the two can never disagree about a file; a PNG that has gone missing falls back to the app's own glyph rather than drawing a broken image. The set is chosen in Settings → Appearance beside the theme and remembered the same way. Keys are decided rather than guessed (`core/extensions/extension_keymap.dart`): `Mod` *is* `Ctrl` here, so every chord is normalised before anything is worked out; an extension **may** take one of CodeForge's own keys, and the move is reported; two extensions may **not** take one from each other — there is no honest way to choose between them, so the key goes to nobody and both claims are named. A table of the app's own 23 keys is held to the page's sources by a test, so a key added there cannot be shadowed quietly.

**The editor (W3, third session).** What the extensions add to the editor travels in one protocol message, `editor.contributions`, which carries the whole state every time: switching an extension off is the same message with less in it, and the page keeps no record to go stale (EDITOR_ARCHITECTURE §12). The host replays it on `editor.ready` **before** reopening the documents, because a document may be opened under a language only that message carries. Three decisions:

- **A contributed language rides beside the editor's own, not in it.** `doc.open` and `doc.setLanguage` gained an optional `contributedLanguage` key — `<extension id>/<language id>` — while `language` stays one of the ten the page knows. `LANGUAGE_IDS` is frozen; a page that does not know the key shows the file as plain text, which is what it would have shown anyway.
- **Only a file the editor has nothing for is offered around.** A `.py` file stays Python whatever is installed, and a file held as plain text for its size stays plain: colour never overrides what the app already decided, and the status strip names whichever one is colouring the file.
- **The page's validator repeats the installer's caps** rather than trusting a message because a file was checked once at install. Both ends of the protocol carry the same numbers, and `editor_protocol_test.dart` and `protocol.test.ts` run the same fixtures over them.

**Done (W3, fourth session).** The golden baselines a `[bootstrap]` run writes are in: `test/goldens/extensions/{theme_gallery,icon_set}_{dark,light}.png`, a contributed theme over the whole component gallery and a contributed icon set over a tree, in both brightnesses (CI 46375535481, the whole suite green at 1622 tests). The picture is of the gallery body rather than the scaffold, because the gallery is taller than the viewport, so the body paints the theme's own page colour behind it — otherwise a light theme's baseline is dark text on nothing. Two of the three test failures that round were the fixtures' own fault and worth recording: the light fixture's `syntaxComment` read 4.18:1 on its own sunken surface, so the reader refused the theme exactly as it should, and an icon fixture named a glyph this build does not draw, which the Tier 0 reader refuses whole. **What remains of G3 is W4's:** the claims a contested key produces are resolved and reported in the model, and the panel that shows them to the user is on that week.


- **A theme** contributes a full colour set. It becomes a `CfColors` and, through `editor_appearance.dart`, the editor page's palette — one path, so the whole app changes together. **The contrast gate runs at install:** a theme whose text fails 4.5:1 on its own surfaces is refused, with the failing pair named, exactly as CI refuses one of ours (UI_DESIGN_SYSTEM §8).
- **A file-icon set** maps whole names and extensions onto the glyph set, or onto an asset the package carries, within a size cap.
- **Snippets** become `@codemirror/autocomplete` snippet completions for a language id, with their prefixes and placeholders, listed beside the language server's items and never above them.
- **A keymap** binds the existing `APP_SHORTCUTS` and `EDITOR_COMMANDS` to other keys. It may not bind what the system owns, and a conflict is shown rather than silently won.
- **A simple language** is a JSON token specification — keywords, string and comment rules, brackets, the indent unit — compiled in the page into a `StreamLanguage`. No grammar code ships, so nothing is executed. Whether this lands in W3 or is dropped to a later phase is decided by its cost in the page; a dropped one is written down as a limitation.
- **Reload without a restart:** enabling, disabling or uninstalling a Tier-0 extension changes the app at once (a theme repaints, snippets appear, icons change), and survives a restart.

### W4 — The Extensions screen, grants and the capability model (1–2 sessions) → G4 · **done**

- **The panel** replaces the last placeholder: what is installed, each with its name, version, publisher, what it contributes, its state, and *Disable*, *Enable*, *Uninstall*; the failed ones first, with the reason and a *Details* sheet holding its log.
- **Install from a file** through Android's picker (no storage permission; Phase 3's broker), with the manifest shown before anything is written: what it contributes, what it asks for, and what the app cannot promise ("it runs with CodeForge's own access to your files").
- **The grant dialog** names each permission in plain words, and nothing is granted by default beyond what the contribution needs to exist. Grants are listed and revocable in Settings → Extensions; revoking one disables what needs it, and says so.
- **Accessibility and goldens** as every other panel has (labels, 48 dp targets, 1.3× text).
- **Honest copy everywhere:** SECURITY §1's sentence, in the user's words, on the grant dialog and in Settings.

**As built (W4).** The week went in two slices, and the seam between them is the one worth remembering: **what may be done to the files** and **what the user is told** are two different objects.

- **The screen** (`features/settings/extensions_list.dart`, one list widget behind three hosts — the Settings page, the workbench panel that replaced the last placeholder, and the standalone screen). Rows are ordered worst-first — failed, then not-for-this-version, then needs-your-permission, then on, then off, alphabetically inside each — so the one that wants attention is never scrolled to. Each row carries the name, version, publisher, what it contributes, its state in a sentence, and *Details*, *Remove* and a switch. The keymap claims W3 could resolve but not show are here too: a key an extension took from CodeForge, and a key two extensions both want.
- **The grant dialog** names each permission in the user's words — `workspace.read` is “Read the files in your project” — and shows SECURITY §1's sentence every time, including on the second showing when a grant is being reviewed rather than first given. **Installing is not enabling:** a package arrives switched off, and turning it on asks for what it declared.
- **Install from a file** goes through Android's picker with no storage permission: `StorageBroker.pickDocument({mimeType, suffix, maxBytes})` copies the chosen document into `<cacheDir>/picked/` and hands back a `PickedFile`. The suffix is checked before the copy and the size **twice** — the declared `OpenableColumns.SIZE` before copying, the actual bytes during it, the partial file deleted either way — so a 2 GB video named `.cfext` never reaches the installer. The service deletes the cache copy in a `finally`, and only under `cacheDir`.
- **`ExtensionHost.kt` and `HostExtensionService`** are the two halves: the host does files only (list, inspect, install, remove, sweep) on one serial worker thread, answering on the main thread; the service owns state, grants and wording. **Files win over the register:** a line with no package is dropped, a version that changed re-evaluates grants and forces the extension off, an extension built for a newer CodeForge is **listed as incompatible rather than hidden**, and an unreadable manifest is logged and skipped. The register is written only when its encoding actually changed. Nothing is ever turned on by reconciliation.
- **Two mistakes worth recording.** A fake's field widened from `String?` to `PickedFile?` collided with the folder picker's `pickAnswer` of the same name — one clash, twelve analyzer errors, seventy test files dead at load (CI 46450824082); test doubles need their writers grepped before a type changes. And `Err`'s payload is a `Failure`, not an `ExtensionFailure`: a refusal's code for the log has to be asked for through a narrowing helper.

**What is still owed for G4:** the `ext` gate group and `phone_ext_test.dart` — both W6's — so the screen is proven by widget tests and goldens here, and on a real phone there.

### W5 — Tier 1: the extension host and the API (2 sessions) → G5

**W5 status (checkpoint, not complete):** verified: the closed v1 surface in the TypeScript host (90 Vitest tests, build); the shared protocol fixtures (editor 509 Vitest tests, CI run 50271727211); the editor decorations bridge; the v1 quotas in code and docs; the host bundle's APK placement (`ExtensionHostBundle`, staged by the extension-host job). CI run 50281815556 (commit fd697c2c, after the bootstrap format fix): Dart analyze, Dart tests, Kotlin unit tests, the debug APK, the format check, and the editor and extension-host jobs all pass, so the Dart and Kotlin mirrors and their new fixture counts are verified. Still red, not caused by W5: the sealed runtime's pinned Debian packages (curl, libcurl, openssl and others) are no longer in the pool index, so `release_build`, its two dependent gates, and the runtime supply-chain job fail. The fix is a `[repin]` commit, which changes the shipped runtime's packages (openssl 3.6.5 to 4.1.1 among them), so it needs the owner's decision. Still open: the Kotlin and Dart backends for each API method, the Pigeon additions (a `[bootstrap]` commit), activation events, command registration into `CommandRegistry`, and routing views into the Extensions panel. G5 is not met.

- **The host** (whatever W1 chose), one for all enabled extensions or one per extension, as the measurements decide: started on the first activation event, not with the app; stopped when the last extension that needs it is disabled or idle.
- **The protocol:** a versioned, typed message pair as the editor's and the LSP's are, with fixtures run on both sides; every call names its extension, and the host refuses a call an extension has no grant for — **the check is in the app, never in the extension's own process**.
- **The API surface for v1:** `commands.register/execute` (into the real command registry, so an extension's command is in the palette), `ui.notify/quickPick/statusBar`, `workspace.readFile/list/onChange` (within the open project, within the grant), `editor.insert/selection/decorate`, `storage.get/set` (the extension's own small key-value store). Anything not on the list does not exist; `terminal.spawn` and `network` are §10's question.
- **Activation events:** `onCommand:`, `onLanguage:`, `onStartupFinished` — lazy, so an installed extension that is never needed costs nothing but its manifest.
- **Quotas and failure:** a memory cap, a timeout per call, a cap on how often an extension may be restarted, and a crash that disables the extension with its reason on the panel while the IDE goes on. A wedged extension is ended with its whole tree.

### W6 — The extension gate on real targets (1–2 sessions) → G6

- **The emulator gate's new `ext` group,** in the real app: a Tier-0 package installed from a file, the theme applied, snippets offered, icons changed, the whole thing disabled, enabled and uninstalled with nothing left behind; a Tier-1 package installed, its command run from the palette, its view drawn, its permission refused when revoked; a deliberately bad package corpus refused one by one (a zip bomb, a `..` path, a symlink, an unknown field, a bad `api`, a broken digest, a theme that fails contrast); and an extension that crashes, loops and allocates — each contained, with the app still drawing.
- **Test Lab's Pixel 8a** runs `phone_ext_test.dart`, judged on the budgets §10 item 4 settles.
- **For the owner's phone** (W7's checklist): installing a real package by hand, the grant dialog on a phone screen, a theme on a real display, and an extension that misbehaves.

### W7 — Docs and the phase exit (1 session) → G7

- **The docs:** EXTENSION_API v1 (rewritten), ADR-0017, SECURITY §5 as built (with its threat table, as §2.3 and §2.4 have), ARCHITECTURE, UI_DESIGN_SYSTEM, PERFORMANCE, TESTING, BUILD_AND_RELEASE, REPOSITORY_STRUCTURE, TECH_STACK, `docs/store` (what extensions mean for Play's answers), ROADMAP, README, CHANGELOG, AGENTS' documentation map.
- **The exit:** PHASE_8_REPORT, PHASE_8_PHONE_CHECKLIST and the exit gate.

## 4. Deliverables

- `ExtensionHostTest` and its numbers; ADR-0017; EXTENSION_API.md v1.
- The `.cfext` format, the manifest schema, the installer, the register and `ExtensionService` with its fake.
- Tier 0: themes, file icons, snippets, keymaps, and a simple language if it fits.
- The Extensions panel, install from a file, the grant dialog, Settings → Extensions.
- Tier 1: the host, the protocol, the API surface, activation, quotas and containment.
- The `ext` gate group, `phone_ext_test.dart`, and the bad-package corpus.
- SECURITY §5 as built, PHASE_8_REPORT and PHASE_8_PHONE_CHECKLIST.

## 5. Acceptance criteria (measurable gates)

| Gate | Criterion | Evidence |
|---|---|---|
| **G1 Host** ✅ | The three candidates measured on API 26 to 36 and the arm64 phone: start, memory, round-trip, and what a crash takes with it (the renderer count for the WebView candidate). ADR-0017 records the choice with the numbers, and EXTENSION_API v1 is written from it | **met**: five legs (gate `46265775352`) and the phone (Test Lab `46267698122`), [ADR-0017](../adr/0017-extension-host.md) and [EXTENSION_API.md](../EXTENSION_API.md) v1 written |
| **G2 Package** ✅ | Every bad package in the corpus is refused with its reason and leaves nothing behind; a good one installs atomically, is listed, and survives a restart; uninstall leaves no file, grant or state | **met**: `ExtensionPackageTest`, `ExtensionManifestTest`, `ExtensionInstallerTest` (JVM) and `extension_manifest_test.dart`, `extension_register_test.dart` (Dart), all in CI |
| **G3 Tier 0** ✅ | A theme, icons, snippets and a keymap take effect without a restart and go cleanly; a theme failing 4.5:1 is refused with the pair named; goldens for both themes | **met**: `extension_theme.dart`, `extension_tier0.dart`, `ExtensionTheme.kt` and `Tier0Content.kt` with the gate at install, the live-apply tests, and `extensions/{theme_gallery,icon_set}_{dark,light}.png` (CI 46375535481); the last piece, showing a contested key to the user, landed with the W4 panel |
| **G4 Screen and grants** | In the real app: installed from a file, granted, listed, disabled, enabled, uninstalled; a revoked grant disables what needed it and says so; labels and 48 dp targets at 1.3× text | **built**: the screen, the grant dialog, the picker and `HostExtensionService` with `extensions_screen_test.dart`, `host_extension_service_test.dart`, `accessibility_test.dart` and `extensions/{screen,grant_dialog}_{dark,light}.png`; **owed**: the phase gate's `ext` group and the phone, both W6 |
| **G5 Tier 1** | An extension's command appears in the palette and runs; the API answers only what is granted; an extension that crashes, loops or allocates is contained and the IDE goes on; nothing of it is left running | the phase gate's `ext` group, CI |
| **G6 Budgets** | On the arm64 phone: the budgets as decided (§10, item 4). On the emulator: the same figures recorded | Test Lab, the phase gate |
| **G7 Docs** | EXTENSION_API v1, ADR-0017, SECURITY §5 as built with its threats, the docs synced, PHASE_8_REPORT and the phone checklist written | the documents |

Each work package ends as Phase 7's did: CI green, the phase gate, a `[testlab]` run in its own commit when the phone is involved, the docs updated, a report in chat, then the owner's "next".

## 6. Tests

| New suite | Where |
|---|---|
| JVM: the package reader (the bad corpus), the installer's atomicity, the host's process handling | CI's quality job |
| Instrumented: `ExtensionHostTest` (W1), then the installer against the real filesystem | the runtime legs, Test Lab |
| Dart: the manifest schema, the register, the grants, the contribution points, the panel, the dialogs; goldens | CI |
| vitest: snippets, the simple-language compiler, and any new protocol types | CI's editor job |
| Integration: `ext_test.dart` | the phase gate |
| `phone_ext_test.dart` | Test Lab |

## 7. Documentation

EXTENSION_API (rewritten as v1), ADR-0017 (new), SECURITY §1 and §5, ARCHITECTURE, UI_DESIGN_SYSTEM (themes from a package), EDITOR_ARCHITECTURE (snippets, simple languages), PERFORMANCE (the extension budgets), TESTING, BUILD_AND_RELEASE, REPOSITORY_STRUCTURE, TECH_STACK, THIRD_PARTY_NOTICES (written by CI, if W1 adds a dependency), AGENTS' documentation map, docs/store (the listing and the data safety form, if extensions change an answer), ROADMAP, README, CHANGELOG, PHASE_8_REPORT, PHASE_8_PHONE_CHECKLIST.

## 8. Known limitations (planned) and out of scope

- **An extension is not sandboxed from the user's own data** (SECURITY §1). Whatever runs it shares the app's UID. The permission system is a policy layer with quotas and a bridged API, and every document and dialog says exactly that.
- **No Marketplace compatibility,** and no VS Code API. A manifest subset mapping is a later phase's choice, if ever.
- **No background extensions:** nothing runs while the app is not running, and nothing starts with the app.
- **One view at most** from a Tier 1 extension, in the panel it declares; no new editors, no new activity bars.
- **No native code, no new runtime packages** from an extension, in any tier.
- **Updates are explicit:** the user installs a new version, and the old one's grants are re-asked when it asks for more.
- **What ships with the app:** CodeForge's own themes stay built in. Extensions add; they do not replace what is there.

## 9. Risks & mitigations

| Risk | Mitigation |
|---|---|
| "Crash-isolated" cannot be met in the app's process, or the WebView's shared renderer | W1 measures all three candidates before anything is built; ADR-0017 records what is true, and the claim in the docs matches it |
| Play's rule on downloaded executable code (PHASE_5_PLAN §9, the open queue item) | v1 installs from a file the user already has. Any catalogue is reviewed, hash-pinned and explicit, and the owner decides it (§10, item 3) before it is built |
| A malicious or careless package damages the install | Every entry checked before it is written, atomic staging, no links, no executable bits, caps on size and count; the bad corpus is a gate |
| A theme makes text unreadable | The contrast gate runs at install, as it runs in CI for ours |
| An extension's memory or loop freezes the app | Quotas and a timeout per call; a wedged extension ended with its tree; the frames measured on the phone while extensions work |
| The API surface grows past what can be reviewed | v1's list is closed in W5 and written in EXTENSION_API; anything else needs an ADR |
| The editor page grows past its budget | Snippets and the simple language use packages already in the bundle; the size is recorded at every build |
| Test Lab's five daily tests, and its end on 2027-09-30 | One phone run per gate, as before; ROADMAP's queue holds the successor |

## 10. Owner actions and decisions, in order

1. **Phase 7 accepted on 2026-11-29** (the owner's "next", after the exit gate passed). Its phone checklist and the earlier ones are still open, and non-blocking.
2. **Where an extension's code runs** (ADR-0017), after W1's numbers:
   - **(a) A node process under the sealed runtime** — a real OS process, ended with its tree, with the limits Phase 6 measured; costs a process's memory and a start-up.
   - **(b) A hidden WebView page** — no new dependency, but it joins the renderer the editor already uses, so a crash there is probably the editor's crash too (W1 measures it).
   - **(c) QuickJS in the app's process** — the smallest and fastest, with an instruction budget; new native code in the APK, and no isolation at all.
   - **The agent expects to recommend (a)** on today's evidence, and will bring W1's numbers with the recommendation.
3. **Distribution and trust** (EXTENSION_API §5), by W2:
   - **(a) Sideload only** in Phase 8: a `.cfext` the user already has, through Android's picker.
   - **(b)** (a), plus a curated index in this repository — PR-reviewed, hashes pinned, downloaded only when the user asks.
   - **The agent recommends (a) for Phase 8,** with (b) designed but not built, because it touches Play's rule on downloaded executable code and the licence review.
4. **The extension budgets,** proposed at W1's end from its numbers: activation to a command being ready, memory per extension, the app's frames while an extension works, and the install's time — which are judged and which are only recorded.
5. **The permissions a v1 extension may ask for:** whether `terminal.spawn` and `network` are grantable at all in Phase 8, or whether v1 stops at the workspace, the editor, the UI and its own storage. The agent recommends stopping there, and adding the other two when there is a reason the user can see.
6. **Non-blocking, carried from Phase 7:** the phone sessions; the first release (the keys and the licence review); Play's account, testers, forms and declarations; what runs the arm64 tests after Test Lab.
7. **Left to the agent,** unless the owner wants them: the package format's details, the manifest's field names, the API's exact shapes, the panel's layout, the quotas' numbers, and how a failed extension is shown.
