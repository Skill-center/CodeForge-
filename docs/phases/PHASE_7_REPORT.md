# Phase 7 Report — Git & Source Control

**Status:** **Accepted by the owner on 2026-11-29** (the owner's "next", on the exit gate's green run). All seven gates are met (§4). The phone session (§8) and the owner's release and Play actions (§10) are still open, and non-blocking · **Date:** 2026-11-28 · **Branch:** `arena/f57c33ee-codeforge`
**Plan:** [PHASE_7_PLAN.md](PHASE_7_PLAN.md) · **Spec:** §8 Phase 7 (Git and source control), §7 (security), §9 (performance: measure, never assume) · **Rule:** every claim below cites a CI run, a phase gate or an evidence commit. Where something was not measured or not met, this report says so.

---

## 1. Summary

Phase 7 gives CodeForge source control, on the Git that Phase 4 already put in the app:

- **Proven before anything was built on it.** W1's `GitTest` ran Git's local work, a remote with a password, HTTPS to github.com, an SSH probe and a 10,000- and a 50,000-file repository through the launcher on API 26, 27, 28, 34 and 36 and on Test Lab's Pixel 8a (phase gate 45250655049; [ADR-0016](../adr/0016-git.md)). It found that **git could do nothing beyond its builtins in the runtime**: its compiled-in paths are Termux's official prefix, and `git init`, `git clone` and HTTPS had failed since Phase 4, unnoticed, in the terminal as well as everywhere else. `GIT_EXEC_PATH` and `GIT_TEMPLATE_DIR` in the launcher's environment fixed all of it (`fc9df410`).
- **A host that decides what Git may run** (Kotlin `git/`, phase gate 45626687240). `GitCommands` lists 19 operations and the options each one takes; anything else is refused. Twelve fixed settings and five variables go on every command, which a repository's own configuration cannot change for that command: no fsmonitor, no `ext::` transport, no pager, no colour, no identity git guesses, no signing, housekeeping in the foreground, `GIT_TERMINAL_PROMPT=0`. `GitRunner` names a project by its folder, never by a path from Dart, streams up to 64 MiB NUL-separated, allows one write at a time per repository with reads alongside, ends a Stop with the whole tree, and logs an operation and its exit, never an argument, a path or a URL.
- **A service, parsers and a controller in Dart** (the same gate): `HostGitService` over Pigeon, the parsers of porcelain v2, `log`, `for-each-ref`, `diff-tree` and progress against 13 fixtures of git's real output and fuzzed, typed failures, and `GitController`, which refreshes the open project's status after each operation, after a save, on the watcher's batches, on a change in `.git` and on resume — debounced, one at a time, the newest winning.
- **Credentials that never leave the Keystore in the clear** (phase gate 45682652174). A token or an SSH passphrase is sealed with AES-256-GCM under a key that cannot be exported, bound to its entry, in a file backup leaves out. It reaches Git only through **Git's own credential helper**, on two FIFOs belonging to that one operation, and ssh only through `SSH_ASKPASS`. Clone, fetch, pull and push run over HTTPS or SSH with progress and *Stop*; a URL carrying a password or a token is refused with that reason; a refused token is erased. **The secret was found in 0 files and 0 processes** on every target, and again in the real app (§7.3).
- **The *Source control* panel** (CI 45814316019; the real-app run in gate 46149418481): the branch with its upstream and how far ahead and behind; changes staged, unstaged, discarded, with a commit box that says in one sentence why it cannot commit; branches created, switched and deleted; the last 100 commits with their files; a stopped merge resolved file by file or aborted. The explorer wears Git's colours, and the status strip's branch chip opens the panel.
- **Diffs where the user edits** (CI 46054276473; gate 46149418481): `@codemirror/merge` 6.13.0 in the editor page, one column on a phone and two on a wide screen. A changed file is shown against the staged version or the last commit with *Revert this change* on each change — an ordinary edit that Ctrl+Z takes back — and a commit's file read-only against the one before it. The page grew 10,315 B gzipped, 2.1 % of its budget.
- **Within its budgets on a phone.** On Test Lab's Pixel 8a with Android 14, in a profile build, in the real app on a 10,000-file repository (Test Lab 46179408476):
  - the panel's status drawn in **136.5 ms** at the 95th percentile clean, **157.2 ms** untracked and **131.4 ms** with a hundred files changed (budget 500 ms);
  - **1.7 %** of frames over 32 ms while the whole repository was cloned, **3.6 %** while the ten thousand were committed, **0.0 %** while a status ran (budget 5 %), and **not one frozen frame** anywhere;
  - recorded: the clone 4,775 ms for all 10,000 files, the commit 3,496 ms, and the app at 507.6 MB of PSS before the clone and 583.8 MB after.
- **Real targets, every gate:** emulators with Android 8.0, 8.1, 9, 14 and 16, and, in three of the gates, Test Lab's physical Pixel 8a in the same run.
- **Reviewed:** [SECURITY.md](../SECURITY.md) §2.4 holds the Git boundary's threats and their proofs, and §4 the credential store as built. [GIT_ARCHITECTURE.md](../GIT_ARCHITECTURE.md) describes the whole of it as built.

**All seven gates are met** (§4). Not met, or still open, and why:
- **No phone checks by a person yet** (§8). [PHASE_7_PHONE_CHECKLIST.md](PHASE_7_PHONE_CHECKLIST.md) is written: a real repository cloned from GitHub with a token, a commit pushed and seen on the website, Gboard in the commit box, a diff on a phone's screen. Nothing in Phase 7 has met a real keyboard or a real network in a person's hands.
- **No authenticated clone over SSH against a real host.** W1's `sshd` fixture refused the app's user before authentication, so what is proven is the client: an ed25519 key made and read back with a passphrase only the store holds, GitHub's handshake offered that key and refused at the unknown host key, with GitHub's published fingerprint (W1 and W3, every target). The phone checklist is where a real SSH clone is proven.
- **The commit box in a repository of ten thousand changes** sits under every one of them, and reaching it lays all ten thousand rows out in one frame: 147.8 s on the gate's emulator (§7.3). The app never froze in the measured windows because the measured work never goes through that jump, but a user who scrolls there will wait. §9.2 carries it.
- **No binary release yet** (ADR-0010): the owner's keys and the licence review.
- **Git's memory is recorded, never budgeted,** as the owner decided: 76.2 MB more after a 10,000-file clone, in one renderer.

## 2. Evidence index

| Work package | Done | CI runs | Phase gates | Test Lab |
|---|---|---|---|---|
| The plan | 2026-11-23 | 45236523396 | — | — |
| W1 The Git spike | 2026-11-23 | 45239293138 ✗, 45242102178, 45248146169 (git's paths); 45263346970 and 45270694021 (the docs) | 45244989137 cancelled, **45250655049** ✓ | in the gate: Pixel 8a, 49 of 49 |
| W2 The host and the service | 2026-11-25 | 45281823330 ✗, 45283948595 (`+1353`), 45623732053; 45659934158 (the docs) | 45620932879 cancelled, **45626687240** ✓ | in the gate: 55 of 55 |
| W3 Remotes and credentials | 2026-11-25 | 45661100550 ✗, 45668717786 ✗, 45673678523 ✗, 45679760414 (`+1376`, 284 Kotlin); 45747445813 (the docs) | **45682652174** ✓ (its first attempt failed in Phase 6's `lsp` group; run again, it passed) | in the gate: 59 of 59 |
| W4 The Source control panel | 2026-11-26 | 45751281740 ✗, 45753083788 ✗, 45810921329 ✗, 45814316019 (`+1411`, 285 Kotlin); 45839043171 (the docs) | 45817035219 ✗ (a race in Phase 6's `lsp` test), **45828081837** ✓ | — |
| W5 Diffs in the editor | 2026-11-27 | 46044053602 ✗, 46047852537 ✗, 46051096461 ✗, 46054276473 (`+1441`, 476 vitest), 46067126976 (the docs) | **46057427130** ✓ | — |
| W6 The Git gate on real targets | 2026-11-28 | 46073352109 ✗, 46110048691 ✗, 46111411540 (478 vitest), 46170644082, 46177779118 ✗; 46186959876 (the docs) | 46112593790 ✗, 46118682499 ✗, 46124081995 ✗, 46130187316 ✗, 46136322814 ✗, 46142496153 ✗, **46149418481** ✓; 46157328074 ✗ and 46172819562 ✗ (Test Lab), **46179408476** ✓ (both) | **46179408476**: Pixel 8a, 60 of 60, the budgets judged and met |
| W7 The docs and the phase exit | 2026-11-28 | 46200833998 (this report with the gate's result in it) | **46191829702** ✓ (the exit gate, `d4cd384a`) | not asked: the phone's evidence is 46179408476, on the same code |

Every ✗ is explained in §9.3. A `[phase-gate]` push gives one run whose verdict covers CI, the emulator, the five runtime legs and, with `[testlab]`, the Pixel 8a. The gates' evidence is committed back to `app/ci-results/gate/` and `app/ci-results/runtime-gates/`, Test Lab's to `app/ci-results/testlab/`, and the runtime job's to `runtime/ci-results/`. Test Lab's plan allows five physical-device tests a day, counted from midnight Pacific time (08:00 UTC in winter); W6 spent four of 2026-11-28's five, which is why the exit gate runs the emulators and the legs and leans on 46179408476 for the phone.

## 3. What was built

- **The spike (W1):** `androidTest/.../runtime/GitTest.kt` (7 cases) through the launcher's command mode; the local HTTP server in the runtime's own python driving `git http-backend` with Basic authentication, which every later package reuses; `RuntimeEnvironment`'s `GIT_EXEC_PATH` and `GIT_TEMPLATE_DIR`; [ADR-0016](../adr/0016-git.md) with the numbers.
- **The host (W2; Kotlin `git/`):** `GitCommands.kt` (the 19 operations, their options, the fixed settings and variables, paths after `--` and never in `.git`), `GitRunner.kt` (projects resolved in `<filesDir>/workspaces`, records at NUL or newline, batches, caps, one write at a time, at most 8 runs, Stop with the whole tree, progress from stderr), `GitHost.kt`, and the Pigeon API `pigeons/git_api.dart` (`GitApi` run and stop, `GitEvents` output, progress and exited). `CommandRunner` (Phase 4) gained a command's own variables, the separators and stderr's progress.
- **The service and the app's state (W2; Dart):** `services/git/host_git_service.dart` over `PigeonGitHost`; `core/git/` — the parsers (`status_parser.dart`, `history_parser.dart`), the models and `git_errors.dart`'s `GitProblem`; `application/git/git_controller.dart`; Settings → Source control's identity, written to the runtime home's `~/.gitconfig` so the terminal's git commits as the same person; the status strip's branch chip.
- **Remotes and credentials (W3; Kotlin `git/`):** `CredentialStore.kt` (one file in `no_backup/`, a line per entry, AES-256-GCM under the Keystore key `codeforge-git-credentials`, the entry's kind, host and user as associated data, at most 256 entries), `CredentialChannel.kt` (a folder and two FIFOs per run, mode 600), `CredentialBroker.kt` (git's `get`, `store` and `erase`, and ssh's questions, for exactly the host that asked), `SshKeys.kt` (one ed25519 key, a 32-byte random passphrase only the store holds, `IdentitiesOnly`, the runtime's `known_hosts`, `StrictHostKeyChecking=ask`), and `GitUrls.kt` with `core/git/git_urls.dart`, the same rules both sides over `test/fixtures/git/urls.tsv`. In the app: Home → *Clone repository*, the credential and host-key prompts above every screen, Settings → Source control's *Accounts* and *SSH key*.
- **The panel (W4):** `features/workbench/panels/git_panel.dart` — the header with the branch, the upstream and *Fetch*, *Pull*, *Push* behind the progress sheet; *Changes*, *Branches* and *History*, each with its count; a 48 dp row per change with only the buttons that fit its state; the commit box with *Amend the last commit* and a `commitProblem` sentence; a stopped merge's conflicts first, with *Abort the merge*. `application/git/git_file_states.dart` colours the explorer (the worst state per path, a folder the worst under it, a rename at both ends) through `CfTreeRow`'s `stateColor`, `stateLetter` and `stateWord`. A project that is not a repository offers *Make it a repository*; a folder from shared storage offers *Import as project*, whose per-file limit went from 64 MiB to 4 GiB so a big pack arrives whole.
- **Diffs in the editor (W5):** `editor/src/editor/diff.ts` (`unifiedMergeView` in the document's own compartment, `MergeView` in a sibling div, the palette's `diffAdded` and `diffRemoved`, 48 dp controls, revert offered only where the user may edit); the protocol's `diff.open` and `diff.close` with eight fixtures run on both sides; `EditorHost.openDiff/closeDiff`, `DocumentController.showDiff` and `openRevision` (a `path@hash` tab, never saved or watched); `application/git/git_diff_controller.dart`, which chooses the older text; the *too large to compare here* banner above `maxDiffChars`.
- **The Git gate (W6):** `editor/src/editor/diff.ts`'s `revertChunk` command, so a test can revert without tapping inside the WebView; `app/integration_test/git_measure.dart` (the local server, the 10,000-file repository, `measureStatuses`, `measureFrames`, the secret sweep over `/proc` and the files, and `GitDriver`, the panel driven as a finger drives it); `git_test.dart`, the gate's `git` group; `phone_git_test.dart`, judged by `gate_results.py --require` on Test Lab; the group in `app/tool/ci/emulator_gate.sh`, with the gate's limit raised from 100 to 130 minutes.
- **W7:** GIT_ARCHITECTURE as built, ADR-0016's *As built, at the phase's end*, SECURITY §2.4 with the real app's evidence, ARCHITECTURE §2.13, EDITOR_ARCHITECTURE, RUNTIME_INTEGRATION, PERFORMANCE, TESTING §1.7 and §5, BUILD_AND_RELEASE §2.7, REPOSITORY_STRUCTURE, TECH_STACK, `docs/store`'s listing and data-safety drafts, ROADMAP, README, the CHANGELOG, this report and [PHASE_7_PHONE_CHECKLIST.md](PHASE_7_PHONE_CHECKLIST.md).

## 4. Gate by gate

| Gate | Result | Evidence |
|---|---|---|
| **G1 Spike** | **Met.** On API 26 to 36 and the Pixel 8a: `status --porcelain=v2 -z` byte for byte after each step, a diff, a log, branches, a fast-forward merge, and a conflict listed with its three stages, resolved with two parents; clone, push and pull through `git http-backend` with the password reaching git only through the credential helper (421, 405 and 338 ms on the phone), a wrong one refused and erased, and the password in no file of the home; HTTPS to github.com with the payload's certificates as they are (408 ms); an ed25519 key made and read back, and GitHub's handshake refused at the unknown key with its published fingerprint; 10,000 files committed and their status at 85 / 134 ms (p50 / p95), 50,000 at 183 / 262 ms. ADR-0016 records the choices with the numbers | phase gate 45250655049 (Test Lab 49 of 49 in the same run); ADR-0016 |
| **G2 Host and service** | **Met.** `GitCommandsTest` (11) and `GitRunnerTest` (11, real processes) hold the host to its list; `GitHostTest` 6 of 6 ran each operation of the fixed set through the runner with the runtime's git on every target. The parsers passed 13 fixtures of real output and fuzzing; the service and the controller passed against the fake. Through the host the phone's clean status of 10,000 files was 87 / 114 ms — W1's figure through the launcher alone, so the host adds no cost to measure | CI 45283948595; phase gate 45626687240 (Test Lab 55 of 55) |
| **G3 Remotes and credentials** | **Met.** `GitRemoteTest` a to d on every target: a secret sealed by the real Android Keystore and opened again; a clone that asks the user and one that takes the token from the store (282 and 238 ms on the phone); push, fetch and pull (415, 475, 303 ms); a refused token refused and its entry erased; a clone stopped while the user is being asked, leaving no process and no half-made project; an ed25519 key made with a passphrase through askpass. **The token was found in 0 files** of the home, the project and the store. A URL carrying a secret is refused with that reason, by the same rules in Kotlin and Dart over one fixture file | CI 45679760414; phase gate 45682652174 (Test Lab 59 of 59) |
| **G4 Panel** | **Met.** In the real app on the gate's emulator, with nothing scripted: a project made a repository from the panel's empty state (940 ms) and its first commit written through the commit box (2,901 ms); a branch created in the dialog and switched to; the 10,000-file repository staged with *Stage all* and committed; a clone with the token typed into the credential dialog once and remembered; a push the bare repository really has afterwards; a pull that conflicts, resolved file by file in the panel and committed as a merge with two parents. Before it, against the scripted service: 15 widget tests, 9 controller tests, 4 state tests and 6 goldens | phase gate 46149418481's `git` group, and again in 46179408476; CI 45814316019; `app/ci-results/gate/git.txt` |
| **G5 Diffs** | **Met.** In the real app: a tap on a changed file showed two changes against the staged version with the banner saying so, one was reverted in the page, the file saved and committed, and `git show HEAD:notes.md` held exactly what the revert left. In vitest: `diff.test.ts` (22) and the protocol's 8 new fixtures on both sides. On the built page, `tool/verify_bundle.mjs` opens a diff, checks one *Revert this change* is offered, clicks it, runs `revertChunk`, and checks a read-only document refuses it. The bundle is 319.7 KiB gzipped of 1.5 MiB | phase gate 46149418481's `git` group; CI 46054276473 and 46111411540 |
| **G6 Git budgets** | **Met on the phone, as the owner decided.** On the Pixel 8a, in the app on the 10,000-file repository: status p95 **136.5 ms** clean, **157.2 ms** untracked, **131.4 ms** changed, within 500 ms; frames over 32 ms **1.7 %** while cloning, **3.6 %** while committing, **0.0 %** while a status ran, within 5 %; **no frozen frame**. Recorded: the clone 4,775 ms with all 10,000 files and one credential ask, the commit 3,496 ms, the server started in 628 ms, PSS 507.6 → 583.8 MB in one renderer. On the emulator the same figures were recorded and never judged (§7.3) | Test Lab 46179408476 (`ci-results/testlab/runtime.txt`, `verdict=pass`, 60 of 60); phase gate 46179408476 (`git.txt`) |
| **G7 Docs** | **Met.** GIT_ARCHITECTURE as built, ADR-0016 with its consequences, SECURITY §2.4 and §4, and PHASE_7_PLAN §7's list synced: ARCHITECTURE §2.13, EDITOR_ARCHITECTURE, RUNTIME_INTEGRATION, PERFORMANCE, TESTING, BUILD_AND_RELEASE, REPOSITORY_STRUCTURE, TECH_STACK, `docs/store`, ROADMAP, README, the CHANGELOG. This report and [PHASE_7_PHONE_CHECKLIST.md](PHASE_7_PHONE_CHECKLIST.md) are written | the documents; PHASE_7_PLAN *As built (W7)* |

**The exit gate, 46191829702, passed** (`gate_result=pass`), on this report's own commit `d4cd384a`: every emulator group, all five runtime legs on API 26, 27, 28, 34 and 36 (`verdict=pass` each, 54 instrumented tests apiece — `GitTest` 7, `GitHostTest` 6 and `GitRemoteTest` 4 among them), the runtime build, the supply chain, the quality gates and the editor job. Evidence `8e4acab9` and `bdaae32b`. Test Lab was not asked: four of the day's five physical-device tests had been spent proving W6's budgets, and 46179408476 judged them on the same code (§2). What the exit gate showed again:
- **Git in the real app, whole:** a repository made in 593 ms and its first commit written in 3,058 ms; the diff with its two changes, one reverted and committed; a clone of 5,603 ms with the credential dialog asked once; a push of 1,185 ms; a pull that conflicted, was resolved file by file and committed as a merge with two parents, in 1,219 ms.
- **The token nowhere:** 0 of 191 files and 0 of 213 processes read, over 25 sweeps, with git seen running in every one.
- **The 10,000-file repository:** a status at 122.5 ms at p95 untracked, 378.5 ms clean and 139.5 ms with a hundred changed, and no frozen frame in any window. The phone's budget file then ran on the same emulator through to the end (`git_budget_exit=0`), recorded and never judged.
- **The cold start, 1,016 ms** (Skia 898; the shipped build again 976), against the 1,500 ms budget.
- **One flake, in the gate and not in the app** (§9.3): the `git` group's first attempt stopped at its 30-minute limit just after the branch step, and the group ran again from a clean device and passed in 5 min 22 s. The figures above are the second attempt's.

## 5. Tests

| Suite | Count at Phase 7's end | Where |
|---|---|---|
| Flutter unit, widget, golden, accessibility | **1,441** (1,291 at Phase 6's end): W2 62 more, W3 23, W4 35, W5 30 | CI 46054276473, and green in every run since, last 46200833998; analyze clean, and `dart format` changed none of 382 files. The committed `app/ci-results/test.txt` is older than that: the quality job writes its evidence back only in a `[bootstrap]` run |
| Kotlin (JVM) | **285**, none skipped (228 at Phase 6's end): `GitCommandsTest` 11, `GitRunnerTest` 11, `GitRemoteRunnerTest` 7, `CredentialBrokerTest` 11, `CredentialStoreTest` 7, `GitUrlsTest` 4, and `CommandRunnerTest`, `RuntimeEnvironmentTest` and `FolderCopyTest` grown | CI 46111411540 (`kotlin-tests.txt`) |
| The sealed kernel (JVM) | 23 | every CI run (`sealed-runtime-tests.txt`) |
| The pages (vitest) | **478** in 27 files (448 at Phase 6's end): `diff.test.ts` 22, and the protocol's 8 new fixtures | CI 46111411540's editor job (`app/ci-results/editor/`) |
| Goldens | 38, of which `test/goldens/git/` holds 6 | every CI run (`goldens.txt`) |
| Instrumented (`androidTest/`) | **60 on the phone** (42 at Phase 6's end): `GitTest` 7, `GitHostTest` 6, `GitRemoteTest` 4, and `SyncModesTest`'s sixth Dart test. The runtime legs run all but `SyncModesTest` | phase gate 46179408476; Test Lab 46179408476 (60 of 60) |
| Integration (`integration_test/`) | 40 files: the earlier groups, plus `git_test.dart` and `git_measure.dart` (W6) in the gate's `git` group, and `phone_git_test.dart` on Test Lab | every phase gate, and Test Lab |

[TESTING.md](../TESTING.md) §1.7 describes each Phase 7 suite, and §5 what the two failed phone runs taught about writing one.

## 6. Build artifacts

- **Every CI run:** `codeforge-debug-apk` (every ABI, no runtime; 85,403,480 B), kept 90 days. The release x86_64 APK with its runtime is built and checked, not uploaded: 161,863,860 B.
- **Every phase gate:** `codeforge-phone-profile-arm64`, the phone build — profile mode, arm64, with the runtime. The one Test Lab ran Phase 7's budgets on is run 46179408476's (176,501,587 B, commit `e44609cb`). **For the owner's phone checks:** the exit gate's artifact — run **46191829702**, commit `d4cd384a`, **Actions →** that run **→ Artifacts → `codeforge-phone-profile-arm64`**, kept 90 days. It is the code Test Lab judged, with the W7 documents.
- **Per device on Play (arm64):** a 158.7 MB base module, 79.3 % of Play's 200 MB — 0.2 MB more than at Phase 6's exit. Phase 7 added no runtime package and no asset but the merge view's 10,315 B gzipped.
- **No release:** nothing is published before the owner's keys exist and the licence review is done (ADR-0010; §10).

## 7. Performance

### 7.1 The Git budgets on the Pixel 8a (W6, judged)

| Measure | Pixel 8a, judged (Test Lab 46179408476) | Emulator, recorded (gate 46179408476, debug) | Budget |
|---|---|---|---|
| The panel's status of 10,000 files, clean: p95 (p50; slowest, of 20) | **136.5 ms** (101.8; 146.9) | 644.3 ms (379.7; 705.6) | p95 ≤ 500 ms |
| The same, untracked: p95 (p50, of 5) | **157.2 ms** (118.5) | 243.2 ms (203.0) | p95 ≤ 500 ms |
| The same, with 100 files changed: p95 (p50, of 10) | **131.4 ms** (109.0) | 277.8 ms (145.7) | p95 ≤ 500 ms |
| Frames while the repository is cloned | **1.7 %** over 32 ms, 0 frozen (180 frames, p95 16.8 ms) | 100 % over 32 ms, 0 frozen | ≤ 5 %, none frozen |
| Frames while 10,000 files are committed | **3.6 %**, 0 frozen (111 frames, p95 27.7 ms) | 100 %, 0 frozen | ≤ 5 %, none frozen |
| Frames while a status runs | **0.0 %**, 0 frozen (128 frames, p95 15.4 ms) | 100 %, 0 frozen | ≤ 5 %, none frozen |
| The clone: time, files, credential asks | 4,775 ms, 10,000 files, asked once | — | recorded |
| The commit of 10,000 files | 3,496 ms | — | recorded |
| The app and its renderer, before and after the clone | 507.6 → 583.8 MB of PSS, +76.2, one renderer | 571.5 → 570.9 MB | recorded |

The emulator is a software renderer with no GPU: every frame there is over 32 ms, which is why **the emulator records the frame figures and never judges them** (the same rule the terminal's flood and the language budgets follow). The phone judges. PERFORMANCE §4 has the method: the status is the panel's own refresh, timed from the request to the frame that draws the new list, and the frame windows are Flutter's frames with a progress bar laid over the app so every frame is drawn.

### 7.2 Git through the launcher, the host and the remotes (recorded, every gate)

On Test Lab's Pixel 8a, the same 10,000-file repository as it moved down the stack:

| Where | Clean status of 10,000 files, p50 / p95 | Gate |
|---|---|---|
| The launcher alone (`GitTest`, W1) | 85 / 134 ms | 45250655049 |
| Through the host (`GitHostTest`, W2) | 87 / 114 ms | 45626687240 |
| In the app, the panel's own refresh (W6) | 101.8 / **136.5 ms** | 46179408476 |

The host costs nothing measurable, and the app's parse and panel cost about 20 ms at p95. W1 also measured 50,000 files as a clone leaves them: checked out in 3,586 ms, status 183 / 262 ms, and 187 / 579 ms without the index's optional lock.

Remotes against `git http-backend` on 127.0.0.1 (`GitRemoteTest`, gate 45682652174):

| Measure | Emulators, API 26 to 36 | Pixel 8a |
|---|---|---|
| A secret sealed into the store, then found and opened | 15–208 / 1–7 ms | 112 / 8 ms |
| A clone that asks the user, then one that takes the token from the store | 105–165, 99–158 ms | 282, 238 ms |
| Push, fetch, pull | 99–182, 75–147, 62–130 ms | 415, 475, 303 ms |
| A refused token: refused and the entry erased | 42–85 ms | 247 ms |
| A clone stopped while the user is being asked | 43–84 ms | 161 ms |
| An ed25519 key made with a passphrase through askpass | 121–202 ms | 432 ms |
| The token found in any file of the home, the project or the store | 0 | 0 |

### 7.3 The emulator's `git` group (recorded)

| | Gate 46149418481 | Gate 46179408476 |
|---|---|---|
| A project made a repository, then its first commit | 768 / 2,450 ms | 940 / 2,901 ms |
| A diff shown, a change reverted, the file committed | 2 chunks, 1 reverted | 2 chunks, 1 reverted |
| The clone, with the credential dialog asked once | 6,287 ms | 7,143 ms |
| The push | 1,896 ms | 1,131 ms |
| The pull that conflicts, resolved and committed | 2,160 ms, 2 parents | 1,725 ms, 2 parents |
| The secret sweep while git runs | 0 of 191 files, 0 of 100 processes, 13 sweeps, git seen in every one | 0 of 191 files, 0 of 199 processes, 23 sweeps, git seen in every one |
| The 10,000-file repository's status, p95 | 148.9 untracked / 498.8 clean / 148.4 changed ms | 136.3 / 525.5 / 154.6 ms |
| Reaching the commit box with 10,000 changes | — | **147.8 s** (and 142.7 s back), all of it one frame |

The sweep is the credential proof in the real app: while a fetch runs and after it, every file under the projects, the no-backup folder and the runtime's home is read, and every process's arguments and environment through `/proc`. **The token appears in none of them, in any run.**

### 7.4 Sizes

- **The editor page:** 876.5 KiB, **319.7 KiB gzipped** of its 1.5 MiB budget (327,388 B of 1,572,864 B, sha256 `25a452f8…`, 28 packages), from 309.6 KiB at Phase 6's end. The merge view cost 10,315 B gzipped, 2.1 % of the budget. The terminal page is unchanged at 211.6 KiB.
- **The release APK (x86_64):** 161,863,860 B, from 161,699,500 B at Phase 6's exit.
- **Per device on Play (arm64):** a 158.7 MB base module, 79.3 % of Play's 200 MB, from 158.5 MB.
- **Nothing was added to the runtime:** git 2.56.1 and openssh 10.6p2 were already in the payload and checked against their pins at every gate.

### 7.5 Cold start (release build, emulator, median of 10; budget 1,500 ms)

Phase 6's exit gate: 1,185 ms. Phase 7: W1 1,365 ms; W2 1,300 ms; W6 1,247 ms (Skia 1,034); **the exit gate 1,016 ms** (Skia 898, the shipped build again 976). Git starts with nothing: no Git process runs until a project with a repository is opened.

## 8. The phone checks

- **[PHASE_7_PHONE_CHECKLIST.md](PHASE_7_PHONE_CHECKLIST.md)** (W7), about 25 minutes:
  - a real repository cloned from GitHub over HTTPS, with a personal access token typed into the dialog and remembered;
  - a commit written with Gboard in the commit box, pushed, and seen on the website;
  - a diff on a phone's screen: one column, *Revert this change*, and Ctrl+Z or undo taking it back;
  - an SSH key made in the app, its public half copied to GitHub, and a clone over SSH — the one path CI cannot prove;
  - the explorer's colours, the branch chip, and a `git status` in the terminal agreeing with the panel.
- **[PHASE_6_PHONE_CHECKLIST.md](PHASE_6_PHONE_CHECKLIST.md)**, **[PHASE_5_PHONE_CHECKLIST.md](PHASE_5_PHONE_CHECKLIST.md)**, **[PHASE_4_PHONE_CHECKLIST.md](PHASE_4_PHONE_CHECKLIST.md)** and **[PHASE_3_PHONE_CHECKLIST.md](PHASE_3_PHONE_CHECKLIST.md)** are still open. They can all use Phase 7's exit gate APK, which has everything theirs has.
- All five are non-blocking for acceptance unless the owner decides otherwise. Results go here.

| Run | Date | Phone | Build | Result |
|---|---|---|---|---|
| — | — | — | — | not run yet |

## 9. Deviations and known limitations

### 9.1 Deviations from the plan (documented as built)

- **W1:**
  - **The helper's transport:** only the bash script over two FIFOs was built, and it worked on every target, so the native helper the plan offered as an alternative was never needed.
  - **No clone over SSH:** the runtime's `sshd`, a test fixture, refused the app's user as invalid before authentication. GitHub's handshake proves the client (§1).
  - **HTTPS needed no `http.sslCAInfo`:** the payload's certificates are found as they are, once `GIT_EXEC_PATH` lets git run its own helpers.
- **W2:**
  - **`GitHostTest`, not `GitTest` through the host:** W1's test stays as it was, and a class of its own runs each operation through the host's runner.
  - **More operations than the plan listed:** `rm --cached`, `clean`, `cat-file`, `diff-tree`, `for-each-ref`, `rev-parse`, `check-ref-format` and `config` (the identity's two keys only) — 19 in all.
  - **Settings beyond the plan's:** `user.useConfigOnly=true`, so git never guesses an identity, and `GIT_CEILING_DIRECTORIES` at the projects' folder, so a `.git` the terminal makes above it claims no project.
- **W3:**
  - **`SSH_ASKPASS` is the runtime's bash with a relay as `BASH_ENV`,** not a script of CodeForge's: Android 29+ will not execute a file from app storage.
  - **A store entry is a kind, a host and a user name.** The plan's optional path is not built; git's helper matches on host and user.
- **W4:**
  - A tap on a change opened the file until W5 put the diff there; the same for a file in a commit's sheet.
  - *Fetch*, *Pull* and *Push* are the panel's header, not a section of their own.
  - **§10 (a) as built:** an import's per-file cap went from 64 MiB to 4 GiB, so a repository whose `.git` holds a big pack arrives whole; a run's copy keeps the 64 MiB cap and still leaves `.git` out.
- **W5:** nothing in scope. G5's run in the real app belongs to W6's `git` group, as G4's does.
- **W6:**
  - **The runtime legs already ran `GitTest`** from W1, so that half of W6 was done before it began.
  - **The phone's file measures the budgets alone:** the whole of Git's screen is the emulator group's work, which has a computer attached to drive it.
  - **The page's revert is a command** (`revertChunk`), because a test cannot tap a DOM button inside the WebView. It is the same edit the button makes.
  - **The emulator records the frames and never judges them** (§7.1), and the commit of the 10,000-file repository is made the way the commit box's button makes it, because reaching the box itself costs 147.8 s of layout (§7.3).

### 9.2 Known limitations, carried forward

- **One unexplained hang, once.** The exit gate's `git` group stopped at its 30-minute limit on its first attempt and passed on its second (§9.3). The same group passed first time in the three other runs that have had it. Until it happens again with a log to read, what hung is not known; the gate now keeps a failed attempt's logcat.
- **The commit box under ten thousand changes.** The changes section is a lazy sliver list and the box is its last child, so scrolling to it builds every row. On the gate's emulator that was 147.8 s in one frame. Nothing else in Git is slow, and a repository of that size is rare; a fix (the box pinned outside the list, or the list virtualised in groups) belongs to a later phase.
- **No authenticated SSH clone against a real host in CI** (§1). The phone checklist covers it.
- **What the panel does in Phase 7:** init, status, stage, unstage, discard, commit and amend, branches, the last 100 commits, fetch, pull, push, clone, and a merge resolved or aborted. **Not:** staging a hunk or a line, interactive rebase, stash, tags, submodules, blame, a history graph, cherry-pick or revert of a commit. The terminal's git does all of them.
- **Git LFS and commit signing** are not possible: neither git-lfs nor gnupg is in the runtime, and the host refuses the options that would run them.
- **A host's own features** — pull requests, issues, reviews — are not in CodeForge.
- **Folders from shared storage** get Git through *Import as project* (§10, item 2, (a), decided 2026-11-23). A folder itself is never a repository CodeForge writes to, and a run's copy still leaves `.git` out.
- **Credentials guard against leaks, not against the user's own code.** Everything the runtime runs shares the app's user (SECURITY §1). While a Git operation runs, a program the user started could reach that operation's helper; it answers only for that operation's host, and only while it runs.
- **A repository's own configuration** can still name programs git runs — hooks and filters are the user's code, as *Run* is. A cloned repository brings no hooks and no configuration of its own.
- **HTTPS with a private certificate authority, or through a proxy,** is not supported in Phase 7.
- **One phone.** Every judged figure comes from Test Lab's Pixel 8a. **Firebase Test Lab shuts down on 2027-09-30**; what runs the arm64 tests after it is in ROADMAP's decision queue.
- **No binary release** until the owner's keys exist and a qualified person has reviewed THIRD_PARTY_NOTICES.md and SOURCE_OFFER.md.

### 9.3 Gate history

- **W1:** CI 45239293138 — the SSH probe took a user name the runtime's `whoami` reports differently; fixed in 45242102178. Gate 45244989137 failed on all five legs with git's Termux paths (§1) and was cancelled before Test Lab ran, so it spent no device test; `fc9df410` fixed it and 45250655049 passed whole.
- **W2:** CI 45281823330 — a pattern match used where Dart does not allow one. Gate 45620932879 (API 36 alone) — `GitHostTest` e expected a capped status to end with no exit code, but on a fast target git wrote all 300 records and exited 0 first; the test now accepts both and records which. Its second gate's first attempt failed twice outside Git (Phase 5's `SessionServiceTest` b, and the `keys` group timing out while three of Google Play services' processes were not responding); both passed when run again.
- **W3:** CI 45661100550, 45668717786 and 45673678523 — `GitRemoteRunnerTest`'s key test timed out on the runner while passing here, because **OpenSSH 10 renamed the passphrase question** (`Enter passphrase for "<file>"`, where 9 asked `Enter passphrase`), and the broker answered only the confirmation; `ssh-keygen` then asks for ever. The broker now reads every wording both versions use, and OpenSSH 10's `key fingerprint is: SHA256:…` as well. Two diagnostic steps went in to find it and stay (`junit_failures.py`, and `SshKeys` recording the question it was asked). The gate's own first attempt failed in Phase 6's `lsp` group, a chip read in the frame before its tap; run again, it passed.
- **W4:** CI 45751281740 (a parse error that stopped the quality job before any gate ran), 45753083788 (`GitEntryKind.added`, which git's kinds do not have), 45810921329 (the G7 sweep catching the branch chip at 110.6×15.0 once it could be tapped). Gate 45817035219 failed in Phase 6's `lsp` group again — the test read the page's underline in the same frame as the app's own count — and the step now waits for the underline as the one above it did.
- **W5:** CI 46044053602, 46047852537 and 46051096461 — among them the discovery that **a red run can show green steps**, because the gates are `continue-on-error`; the two *Enforce* steps now name the gates that failed in an annotation, the test digest carries each failure's exception, and the format gate carries the patch `dart format` would write.
- **W6, the gate's five red runs,** each a real fault in the gate's own code and none in the app: `ensureVisible` cannot scroll to a sliver row that was never built (46112593790, 46118682499); a modal sheet's barrier takes the tap meant for the activity bar behind it (46124081995); a route already closing must not be popped again (46130187316); a command of the gate's own cannot run inside a project, so the merge's parents are read through `GitService` (46136322814); and the commit box under ten thousand changes (46142496153) — fixed in 46149418481, which passed every group.
- **W7, the exit gate's one flake:** the `git` group's first attempt stopped at its 30-minute limit (`app/ci-results/gate/git_itest.attempt1.txt`) immediately after the branch step and before the diff. No wait of the test's own gave up, so it was an `await` that never returned — most likely the status the step after the branch asks for. The group clears logcat at the start of each attempt, so none of the app's own words survived it; the gate now keeps them (`git_logcat.attempt<N>.txt`) so a repeat can be read. The second attempt passed in 5 min 22 s, and the same group had passed first time in the two gates before this one.
- **W6, the two red phone runs,** both in the test and neither in the app: Test Lab builds **profile**, and `enterText` is dropped behind an assert there, so the clone dialog was handed an empty URL (46157328074); and the binding reconnects the keyboard only when the field changes, so a field typed into, let go of and typed into again never got its second text (46172819562). The driver now writes the controller and checks what the field holds, and the binding is told to forget the field with the focus (`e44609cb`). CI 46177779118 failed on a `dart format` diff alone. 46179408476 passed both device jobs.

## 10. Next-phase readiness (Phase 8 — Extensions), and the owner's decisions

**Ready for Phase 8:**
- the editor protocol has taken nine message types in Phase 6 and two in Phase 7, each with fixtures both sides run — the shape an extension's commands and themes would use;
- the runtime runs one-shot commands, streamed commands, terminal sessions and long-lived processes on pipes, each ended with its whole tree under measured limits: an extension host is one more of those;
- the credential store exists, sealed by the Keystore, for anything an extension must keep;
- `EXTENSION_API.md` holds the draft from Phase 0, and ADR-0007's interpreter choice is still open;
- the panel, the explorer and the status strip now have three real contributors (files, languages, Git), which is the pattern an extension point has to fit.

**For the owner:**
1. ~~**Accept Phase 7,** or ask for changes.~~ **Accepted on 2026-11-29:** the owner's "next", after the exit gate passed (§4).
2. **The phone session:** [PHASE_7_PHONE_CHECKLIST.md](PHASE_7_PHONE_CHECKLIST.md) (about 25 minutes), with the Phase 3, 4, 5 and 6 checklists, on the exit gate's APK (§6). It is the only place an SSH clone against a real host, a real network and a real keyboard are proven.
3. **The first release** (BUILD_AND_RELEASE §5):
   - the upload key and the release key, as eight repository secrets;
   - whether Play's app signing key is the release key;
   - the licence review. Phase 7 added no package to the runtime and one to the editor page (`@codemirror/merge` 6.13.0, MIT), already in THIRD_PARTY_NOTICES.
4. **Play** ([docs/store/README.md](../store/README.md)):
   - the developer account, Play App Signing, 15 to 20 testers and a contact address;
   - the privacy policy's three placeholders;
   - the data safety form, whose Phase 7 draft now says that Git credentials are sealed on the device and never collected ([docs/store/data-safety.md](../store/data-safety.md));
   - the special-use declaration, drafted in [listing.md](../store/listing.md), whose description now has a SOURCE CONTROL block.
5. **Later:** what runs the arm64 tests after Test Lab, before 2027-09-30; the commit box under ten thousand changes (§9.2); hunk staging, stash and a history graph, each a phase's choice.

Phase 8's plan: [PHASE_8_PLAN.md](PHASE_8_PLAN.md), written on 2026-11-29.
