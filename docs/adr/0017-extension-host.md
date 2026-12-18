# ADR-0017: Where an extension's code runs: a node process under the sealed runtime, one host for all of them

**Status:** Accepted · 2026-11-29 · Phase 8 W1 ([PHASE_8_PLAN.md](../phases/PHASE_8_PLAN.md) W1, which assigns the choice to W1, with numbers) · the host

## Context

- **ROADMAP's Phase 8** asks for extensions that are **crash-isolated**: "manifest + permissions; themes/snippets/commands install/remove/disable; invalid rejected; crash-isolated". Nothing in the app proved which candidate could be, so PHASE_8_PLAN made W1 a spike with no product code in it.
- **[SECURITY.md](../SECURITY.md) §1** already says what cannot change: an extension runs with the app's own user id, so no choice here is an OS sandbox from the user's data. What is on the table is containment of a *crash*, of a *runaway*, and of *memory* — and how much each costs.
- **[EXTENSION_API.md](../EXTENSION_API.md)**'s Phase 0 seed named QuickJS as a candidate "to be evaluated in Phase 8" and left the decision here.
- **What the app already runs:** language servers as node processes under the sealed runtime (ADR-0015, [LSP_ARCHITECTURE.md](../LSP_ARCHITECTURE.md)), started by `libcodeforge-spawn.so` under the session limits, each leading a process group of its own; and two WebView pages, the editor and the terminal ([EDITOR_ARCHITECTURE.md](../EDITOR_ARCHITECTURE.md)).

## Options

- **(a) A node process under the sealed runtime** — `LspHost`'s pattern exactly: the launcher, the session limits, a process group of its own, stdin and stdout as the only doorway, ended with its whole tree.
- **(b) A hidden WebView page** — the editor's and the terminal's pattern, a third page with a bridge of its own. No new dependency and no new process of ours.
- **(c) An interpreter in the app's process** — QuickJS built for the four ABIs, with an instruction budget and an interrupt handler.

## Measured

`app/android/app/src/androidTest/kotlin/dev/codeforge/app/extensions/ExtensionHostTest.kt`, four tests, on every runtime leg (phase gate `46265775352`, commit `5aefe2e1`; the first run `46262940786` is kept below for what it taught) and on a **Pixel 8a** (`akita`, API 34, arm64, a profile build — Test Lab run `46267698122`, `verdict=pass`). No product code: each candidate is started from what the app already has, timed, and taken down.

| | API 26 | API 27 | API 28 | API 34 | API 36 | **Pixel 8a, arm64** |
|---|---|---|---|---|---|---|
| **(a)** start to first answer | 138 ms | 169 ms | 214 ms | 557 ms | 441 ms | **274 ms** |
| **(a)** round trip, p50 / p95 | 347 / 515 µs | 361 / 761 µs | 618 / 1,093 µs | 681 / 14,423 µs | 115 / 981 µs | **827 / 1,460 µs** |
| **(a)** round trip with 64 KiB, p50 / p95 | 1.7 / 5.7 ms | 1.8 / 4.4 ms | 1.8 / 5.0 ms | 5.4 / 29.5 ms | 2.3 / 11.2 ms | **4.1 / 30.0 ms** |
| **(a)** idle PSS, launcher + node | 51.6 MiB | 51.0 MiB | 51.7 MiB | 49.3 MiB | 48.6 MiB | **49.4 MiB** |
| **(a)** PSS holding 16 MiB | 67.8 MiB | 67.1 MiB | 67.8 MiB | 64.7 MiB | 64.5 MiB | **64.4 MiB** |
| **(a)** V8 heap limit, capped / uncapped | 160 / 1,083 MiB | 160 / 1,083 MiB | 160 / 1,083 MiB | 160 / 1,077 MiB | 160 / 1,076 MiB | **160 / 1,120 MiB** |
| **(a)** past the cap | signal 6, 0 left | signal 6, 0 left | signal 6, 0 left | signal 6, 0 left | signal 6, 0 left | **signal 6, 0 left** |
| **(a)** SIGKILL to node | signaled 9, 0 left | signaled 9, 0 left | signaled 9, 0 left | signaled 9, 0 left | signaled 9, 0 left | **signaled 9, 0 left** |
| **(a)** a host that will not stop, ended in | 53 ms | 53 ms | 4 ms | 8 ms | 54 ms | **29 ms** |
| **(b)** first page ready | 257 ms | 264 ms | 287 ms | 507 ms | 271 ms | **341 ms** |
| **(b)** a second page | 39 ms | 46 ms | 54 ms | 30 ms | 48 ms | **37 ms** |
| **(b)** round trip, p50 / p95 | 1,084 / 1,513 µs | 1,211 / 1,812 µs | 1,314 / 1,787 µs | 543 / 711 µs | 257 / 2,216 µs | **2,163 / 7,143 µs** |
| **(b)** renderers for two pages | — | — | — | **1** | **1** | **1** |
| **(b)** one renderer killed | — | — | — | **both pages gone** | **both pages gone** | **both pages gone** |
| **(c)** floor round trip, p50 / p95 | 111 / 307 µs | 101 / 340 µs | 113 / 336 µs | 218 / 329 µs | 14 / 31 µs | **387 / 1,653 µs** |
| **(c)** a runaway thread, interrupted | survives | survives | survives | survives | survives | **survives** |

WebView versions: Chrome 69 (API 26, 28), WebView 61 (27), 113 (34), 133 (36), and the phone's own current WebView. Before API 29 WebView cannot be asked which renderer a page uses, so (b)'s decisive rows are API 34, 36 and the phone.

**What each number means.**

- **(b) fails ROADMAP's criterion, measured.** Two pages in one app share **one** renderer process, and `WebViewRenderProcess.terminate()` — which ends a renderer exactly as a crash does — took **both pages** with it on API 34, on API 36 and on the phone. An extension page that crashes is the editor's crash. That is the end of (b) for Phase 8, and it is the answer the app's own documents could not give.
- **(c) is the fastest and the least contained.** Its floor — the same request and reply, encoded, dispatched and decoded, with no process boundary — is 14 to 218 µs at p50, against (a)'s 115 to 681 µs. So the whole price of a real process is **0.1 to 0.5 ms a call**, against a frame of 16.7 ms. What the floor buys away is everything: an in-process interpreter runs on the app's threads and in the app's heap, a thread that will not stop **survived `interrupt()` on every target** (6 million spins while "interrupted"), and only a cooperative flag ever stopped it. A native crash in such an engine is the app's crash, and it would be new native code in four ABIs.
- **(a)'s cost is a one-off, and its containment is complete.** 138 to 557 ms to start, which lazy activation pays once; ~50 MiB of PSS for the launcher and node at rest; 16 MiB of extension data costs 16 MiB. SIGKILL to node was reported as signaled with **nothing of its group left** on every target; a host that will not stop was gone in 4 to 54 ms; and the app was alive after each.
- **The heap cap binds, but not at the number you type.** With `NODE_OPTIONS=--max-old-space-size=64` V8 reported a heap limit of **160 MiB**; the same host started without it reported **1,076 to 1,083 MiB**. Past that limit node aborted itself (SIGABRT) and left nothing behind, while the app went on. So the cap is a real backstop against a runaway allocation — and the quota must be written in what V8 reports, never in the flag's own number.
- **What the cap does not cover:** memory outside V8's heap. The first run of this spike (`46262940786`) asked for 528 "mebibyte" strings and got them for 5.5 MiB of heap and no resident pages at all — V8 answered `'x'.repeat(1048576)` with a rope it never had to flatten. The probe was rewritten to allocate filled arrays of doubles, which are really there. A `Buffer` would be the opposite mistake: allocated outside the heap, where the cap cannot see it. **A memory quota for extensions cannot be left to `--max-old-space-size` alone** (W5).
- **Payloads are the real cost, not calls.** An empty round trip is sub-millisecond; one carrying 64 KiB costs 1.7 to 5.4 ms at p50 and up to 29 ms at p95. The API must pass ranges and handles, not whole files (W5).

## Decision

**(a): an extension's code runs in a node process under the sealed runtime, started by the launcher under the session limits, exactly as a language server is.** Its messages are JSON objects, one per line, over stdin and stdout, and the app checks every permission on its own side of that pipe.

**One host process for all enabled extensions, not one each.** A host costs ~50 MiB at rest; per-extension hosts would spend that per installed extension for no gain the user can see. The host starts on the first activation event and stops when the last extension that needs it is disabled or idle.

**The heap cap stays, stated in measured terms:** the host starts with `--max-old-space-size`, and what the extension is promised is V8's reported limit, not the flag.

**QuickJS is not built, and the WebView page is not used.** Both can be revisited: (c) if an extension ever needs to run inside a frame's budget, which nothing in Tier 0 or Tier 1 does, and (b) never for code, though an extension's *view* is still drawn by the app, not by a page of its own.

## Consequences

- **An extension's crash is contained from the IDE, and not from another extension.** One shared host means a crash ends every active extension in it; they are reactivated on demand, and the panel says what happened. Per-extension hosts are the way out if that ever matters, at ~50 MiB each. This is written in [EXTENSION_API.md](../EXTENSION_API.md) §7 and in SECURITY §5, in those words.
- **Nothing starts with the app.** An installed extension that is never activated costs its manifest and nothing else; the first activation pays 138 to 557 ms on the emulators and **274 ms on the phone**.
- **Tier 0 needs no host at all.** Themes, icons, snippets and keymaps are JSON read at install; the host is only for Tier 1.
- **W5 owes two things this ADR cannot settle:** a memory quota that also covers what V8's heap does not (a sampler over the host's PSS, or a limit the launcher sets), and an API whose calls do not carry whole files.
- **The runtime is now load-bearing for extensions too.** An extension cannot run before the runtime is installed; the panel must say so instead of failing, as Run and the language servers do.
- **No new dependency, no new native code, no new ABI work** — the launcher, the session registry, the environment and the tree kill are all Phase 4 to 6 code, already measured on five API levels and on an arm64 phone.

## W5 decisions (2026-11-05)

Phase 8 W5 settled what W1 left open. The surface is in [EXTENSION_API.md](../EXTENSION_API.md) §5; the wire in §6.1.

- **The API is closed for v1 as §5 lists it.** It differs from the first draft of PHASE_8_PLAN W5 in two places: `views.register` is in (views were scoped into W5), and `workspace.writeFile` is out (the only write into the project, and not in W5's list). Any other call needs its own ADR (PLAN line 233).
- **The grant is checked in the app, never in the host.** The Dart register owns what an extension was granted. Each extension's set is pushed to the Kotlin gate (`ExtensionGrantGate`), which checks every call before it reaches the backend, and a call the gate has no grant for is refused. The host only checks that a call is well formed. The push and the backend are not built yet, so until they are no extension call reaches any backend.
- **Activation is asynchronous.** An extension's top level may await, and it registers its commands, views and watches only while it activates. A watch is confirmed by the app before any event reaches it, and a refused watch is dropped.
- **Editor decorations use four tones, never colours.** The page keeps each extension's marks apart, maps them through edits, and draws them with its own styles. The selection an extension reads is the page's last report of it.
- **`readFile` answers at most 64 KiB in v1.** Ranges are the cost lever in §5 but are not on the wire yet; they wait for the phone's numbers at G6.
- **Quotas are first values, to be measured at G6.** The whole-tree PSS cap is 256 MiB, sampled every 2 s; the time limits are 5 s to load and 10 s to activate or to answer a command, a view or an event; 3 unplanned restarts per 10 minutes. The V8 heap cap stays as a backstop only: PHASE_8_PLAN line 72 measured that the flag binds at about 160 MiB for 64, so the tree cap is the real quota.

**W5 still owes** (the Pigeon bridge, the Dart backend, the grant push, activation events, the command and view wiring, and the APK's copy of the host bundle), and the G5 gate run on a device. No claim of W5 completion rests on the protocol and host alone.

