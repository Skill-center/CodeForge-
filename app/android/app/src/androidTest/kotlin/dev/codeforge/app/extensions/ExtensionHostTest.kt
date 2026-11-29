package dev.codeforge.app.extensions

import android.content.Context
import android.os.Build
import android.os.SystemClock
import android.system.Os
import android.system.OsConstants
import android.util.Log
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.test.platform.app.InstrumentationRegistry
import dev.codeforge.app.runtime.AssetPayloadSource
import dev.codeforge.app.runtime.EndReason
import dev.codeforge.app.runtime.LauncherStatus
import dev.codeforge.app.runtime.RuntimeCommands
import dev.codeforge.app.runtime.SealedRuntime
import dev.codeforge.app.runtime.SessionKind
import dev.codeforge.app.runtime.SessionLimits
import dev.codeforge.app.runtime.SessionRegistry
import dev.codeforge.runtime.core.HarnessConfig
import java.io.BufferedReader
import java.io.File
import java.io.IOException
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import org.json.JSONObject
import org.junit.AfterClass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.FixMethodOrder
import org.junit.Test
import org.junit.runners.MethodSorters

/**
 * Phase 8 W1, the extension-host spike (docs/phases/PHASE_8_PLAN.md §3, gate
 * G1): where an extension's code could run, measured on every runtime leg
 * (API 26 to 36) and on an arm64 phone, before any of it is built. ROADMAP's
 * MVP for Phase 8 asks for extensions that are *crash-isolated*, and nothing
 * in the app today proves which candidate can be. This class measures, for
 * each, what it costs and what a crash of it takes with it.
 *
 * Nothing here is product code: no extension host, no API, no manifest. Each
 * test starts the candidate from what the app already has, takes its figures
 * and leaves nothing behind. ADR-0017 records the choice with these numbers.
 *
 *   a. **A node process under the sealed runtime** — the language servers'
 *      pattern (LspHost): the launcher (libcodeforge-spawn.so) under the
 *      session limits, leading a process group of its own, the runtime's own
 *      node, stdin and stdout as the only doorway. Start to first answer, a
 *      round trip empty and with 64 KiB, memory at rest and holding 32 MiB,
 *      and what node's heap cap does to an extension that asks for more.
 *   b. **That process's containment** — SIGKILL to node, as a crash or the
 *      kernel's OOM killer would end it: the launcher's status says how it
 *      died and nothing of its group is left, while the app goes on. Then a
 *      script that will not stop (`while (true)`), ended by the session
 *      registry, timed to the last process gone.
 *   c. **A hidden WebView page** — the editor's and the terminal's pattern,
 *      a third page with a bridge of its own. Start to first answer, a round
 *      trip through the bridge, and the question the app cannot answer from
 *      its own documents: whether a second page gets a renderer of its own.
 *      Since API 29 WebView says so itself (getWebViewRenderProcess), and
 *      terminate() ends that renderer exactly as a crash would: this test
 *      kills one page's renderer and records whether the other page dies too.
 *      That is Phase 8's crash-isolation question, measured instead of
 *      assumed.
 *   d. **An interpreter in the app's own process** (QuickJS is the candidate,
 *      PHASE_8_PLAN §10 item 2c) — not built here, and this test does not
 *      pretend to measure an engine it does not have. It measures the *floor*
 *      such an engine could reach: the same request and reply, encoded and
 *      decoded the same way, with no process boundary at all. No in-process
 *      engine can be faster than that, so the floor bounds candidate (c)'s
 *      whole advantage. It also measures the other side of in-process: a
 *      thread that will not stop cannot be killed, only asked.
 *
 * Every figure goes to the device log (RUNTIME_GATE ext_...) and to
 * files/runtime-gate/extension-host-report.txt, which the gate copies out
 * (tool/ci/runtime_gate_leg.sh).
 */
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
class ExtensionHostTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val gate = File(context.filesDir, "runtime-gate")

    private fun record(key: String, value: Any?) {
        val line = "ext_$key=$value"
        Log.i(TAG, "RUNTIME_GATE $line")
        gate.mkdirs()
        File(gate, REPORT).appendText(line + "\n")
    }

    // ----------------------------------------------------------------- (a)

    /**
     * Candidate (a): the runtime's node, started as a language server is, is
     * ready in [START_TIMEOUT_MS], answers a line protocol, and says how much
     * it costs at rest, holding [HOLD_MIB] MiB, and when it asks for more
     * than its heap cap allows.
     */
    @Test
    fun a_aNodeHostStartsAnswersAndIsCapped() {
        File(gate, REPORT).delete()
        record("device_sdk", Build.VERSION.SDK_INT)
        record("abi", Build.SUPPORTED_ABIS.firstOrNull())
        record("candidate_a", "node under the sealed runtime, as LspHost starts a language server")

        val host = NodeHost.start(heapCapMb = HEAP_CAP_MB)
        try {
            record("node_start_ms", host.startMs)
            record("node_version", host.nodeVersion)
            record("node_pid", host.childPid)
            record("node_group", groupOf(host))

            // An empty call: what the boundary itself costs.
            val empty = LongArray(ROUND_TRIPS) { index -> host.call("ping", JSONObject().put("n", index)).second }
            record("node_roundtrip_us", spread(empty))

            // A call carrying 64 KiB, as an extension reading a file would.
            val payload = "x".repeat(PAYLOAD_BYTES)
            val large = LongArray(PAYLOAD_ROUND_TRIPS) { host.call("echo", JSONObject().put("text", payload)).second }
            record("node_roundtrip_64kib_us", spread(large))

            SystemClock.sleep(SETTLE_MS)
            record("node_memory_idle", memory(host.group()))
            record("node_heap_cap_mb", HEAP_CAP_MB)
            record("node_sees", figures(host.call("memory", JSONObject()).first))

            // The control: the same host started with no cap. Whether
            // --max-old-space-size binds at all is the difference between
            // these two heap limits, not an assumption about NODE_OPTIONS.
            val uncapped = NodeHost.start(heapCapMb = 0)
            try {
                record("node_uncapped_start_ms", uncapped.startMs)
                record("node_uncapped_sees", figures(uncapped.call("memory", JSONObject()).first))
            } finally {
                uncapped.close()
            }

            val held = host.call("hold", JSONObject().put("mib", HOLD_MIB)).first
            assertEquals("the host did not hold the strings", HOLD_MIB, held.optInt("heldMib", -1))
            SystemClock.sleep(SETTLE_MS)
            record("node_memory_holding_${HOLD_MIB}mib", memory(host.group()))
            record("node_sees_holding_${HOLD_MIB}mib", figures(held))

            // Beyond the heap cap. What node does with that is the finding —
            // the gate judges the containment below, not this.
            val group = groupOf(host)
            val beyond = host.callOrNull("hold", JSONObject().put("mib", BEYOND_CAP_MIB), CAP_TIMEOUT_MS)
            val ended = host.awaitEnd(SETTLE_MS)
            record("node_beyond_cap_mib", BEYOND_CAP_MIB)
            record("node_beyond_cap_answered", beyond != null)
            record("node_beyond_cap_sees", beyond?.let { figures(it) } ?: "no answer")
            record("node_beyond_cap_status", ended?.let { "reason=${it.reason} exit=${it.exit} signal=${it.signal}" } ?: "running")
            record("node_beyond_cap_memory", memory(group))
            record("node_beyond_cap_group_left", group?.let { groupMembers(it).size } ?: 0)
            record("node_beyond_cap_app_alive", 1)

            // Whatever the cap did or did not do, the host is the app's to
            // end, with everything it started. That is what is required.
            host.close()
            awaitGone(group)
            record("node_cap_cleanup_group_left", group?.let { groupMembers(it).size } ?: 0)
            assertEquals(
                "the host left processes behind when the app ended it",
                0,
                group?.let { groupMembers(it).size } ?: 0,
            )
        } finally {
            host.close()
        }
    }

    /** A reply's fields as one figure line, in the order the script sends them. */
    private fun figures(reply: JSONObject): String {
        val keys = reply.keys().asSequence().toMutableList()
        keys.sort()
        return keys.joinToString(" ") { key -> "$key=${reply.opt(key)}" }
    }

    // ----------------------------------------------------------------- (b)

    /**
     * Candidate (a)'s containment: SIGKILL to node is reported as signaled
     * and leaves nothing of its group; a script that will not stop is ended
     * by the registry, with the time to the last process gone.
     */
    @Test
    fun b_aNodeHostThatDiesOrRunsAwayIsContained() {
        val killed = NodeHost.start(heapCapMb = HEAP_CAP_MB)
        val killedGroup = groupOf(killed)
        try {
            killed.call("ping", JSONObject())
            assertTrue("the host never said which process it is", killed.childPid > 0)
            Os.kill(killed.childPid, OsConstants.SIGKILL)
            val status = killed.awaitEnd(END_TIMEOUT_MS)
            record("node_killed_status", status?.let { "reason=${it.reason} exit=${it.exit} signal=${it.signal}" } ?: "none")
            awaitGone(killedGroup)
            record("node_killed_group_left", killedGroup?.let { groupMembers(it).size } ?: 0)
            assertNotNull("the launcher wrote no outcome for a killed host", status)
            assertEquals(
                "a killed host left processes behind",
                0,
                killedGroup?.let { groupMembers(it).size } ?: 0,
            )
        } finally {
            killed.close()
        }

        // The app is still here: that is the whole point of a process.
        record("node_killed_app_alive", 1)

        val runaway = NodeHost.start(heapCapMb = HEAP_CAP_MB)
        val runawayGroup = groupOf(runaway)
        try {
            runaway.call("ping", JSONObject())
            runaway.send(JSONObject().put("id", -1).put("method", "spin"))
            SystemClock.sleep(SPIN_MS)
            record("node_runaway_answers", if (runaway.callOrNull("ping", JSONObject(), SPIN_PING_MS) == null) "no" else "yes")
            val started = SystemClock.elapsedRealtime()
            runaway.session.end(EndReason.ENDED)
            awaitGone(runawayGroup)
            record("node_runaway_stopped_ms", SystemClock.elapsedRealtime() - started)
            record("node_runaway_group_left", runawayGroup?.let { groupMembers(it).size } ?: 0)
            assertEquals(
                "a runaway host left processes behind",
                0,
                runawayGroup?.let { groupMembers(it).size } ?: 0,
            )
        } finally {
            runaway.close()
        }
    }

    // ----------------------------------------------------------------- (c)

    /**
     * Candidate (b): a hidden WebView page. Its cost, and the decisive
     * question — whether a second page gets a renderer of its own, and
     * whether one renderer's death takes the other page with it.
     */
    @Test
    fun c_twoWebViewPagesAndTheirRenderer() {
        record("candidate_b", "a hidden WebView page, as the editor and the terminal run")
        val pages = try {
            Page.open(context, "ext_a") to Page.open(context, "ext_b")
        } catch (unavailable: Throwable) {
            // A WebView may be absent or unusable on a bare image. The leg
            // records that instead of failing: this is a spike.
            record("webview_available", "no: ${unavailable.javaClass.simpleName} ${unavailable.message?.take(80)}")
            return
        }
        val (first, second) = pages
        try {
            record("webview_available", "yes")
            record("webview_start_ms", first.readyMs)
            record("webview_second_start_ms", second.readyMs)
            val trips = LongArray(ROUND_TRIPS) { index -> first.call(index) }
            record("webview_roundtrip_us", spread(trips))
            record("webview_app_pss_kib", pssKib(Os.getpid()))
            // The renderer is an isolated process of another user id: the app
            // cannot read its memory from inside. The gate's dumpsys does
            // (integration_test/terminal_measure.dart).
            record("webview_renderer_pss", "unreadable_from_app_uid")

            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                record("webview_renderer_shared", "unsupported_before_api_29")
                record("webview_renderer_crash", "unsupported_before_api_29")
                return
            }
            val rendererOfFirst = first.renderer()
            val rendererOfSecond = second.renderer()
            val shared = rendererOfFirst != null && rendererOfFirst === rendererOfSecond
            record("webview_renderer_shared", if (rendererOfFirst == null) "none_reported" else shared)
            record("webview_renderers", if (rendererOfFirst == null) "unknown" else if (shared) 1 else 2)

            // terminate() ends that renderer exactly as a crash ends it.
            @Suppress("NewApi")
            val terminated = rendererOfFirst?.terminate() ?: false
            record("webview_renderer_terminated", terminated)
            if (terminated) {
                val firstGone = first.awaitRenderProcessGone(GONE_TIMEOUT_MS)
                val secondGone = second.awaitRenderProcessGone(GONE_TIMEOUT_MS)
                record("webview_crash_takes_first", firstGone)
                record("webview_crash_takes_second_page_too", secondGone)
                record(
                    "webview_crash_isolated",
                    if (!firstGone) "untested" else if (secondGone) "no: one renderer, both pages" else "yes",
                )
            } else {
                record("webview_renderer_crash", "terminate_refused")
            }
        } finally {
            first.close()
            second.close()
        }
    }

    // ----------------------------------------------------------------- (d)

    /**
     * Candidate (c): an interpreter in the app's own process. The floor it
     * could reach — the same message, encoded and decoded, with no boundary —
     * and the price of having no boundary: a thread that will not stop.
     */
    @Test
    fun d_theFloorOfAnInProcessEngineAndItsPrice() {
        record("candidate_c", "an interpreter in the app's process (QuickJS); not built, its floor measured")
        val dispatcher = { request: JSONObject ->
            JSONObject().put("id", request.optInt("id")).put("result", JSONObject().put("pong", request.optJSONObject("params")?.optInt("n")))
        }
        val trips = LongArray(ROUND_TRIPS) { index ->
            val started = System.nanoTime()
            val request = JSONObject().put("id", index).put("method", "ping").put("params", JSONObject().put("n", index))
            val encoded = request.toString()
            val answer = dispatcher(JSONObject(encoded)).toString()
            JSONObject(answer).optJSONObject("result")?.optInt("pong")
            (System.nanoTime() - started) / 1_000L
        }
        record("inprocess_floor_roundtrip_us", spread(trips))
        record("inprocess_floor_start_ms", 0)
        record("inprocess_isolation", "none: the app's heap, the app's threads, the app's crash")

        // A busy thread cannot be killed. Interrupting it changes nothing;
        // it stops when it decides to look at a flag — which is why an
        // in-process engine needs an interrupt handler of its own, and why
        // a native crash inside one is the app's crash.
        val stop = AtomicBoolean(false)
        val spins = AtomicLong(0)
        val running = CountDownLatch(1)
        val thread = Thread {
            running.countDown()
            while (!stop.get()) spins.incrementAndGet()
        }
        thread.isDaemon = true
        thread.start()
        running.await(SPIN_MS, TimeUnit.MILLISECONDS)
        SystemClock.sleep(SPIN_MS)
        thread.interrupt()
        SystemClock.sleep(SPIN_PING_MS)
        record("inprocess_runaway_survives_interrupt", thread.isAlive)
        val asked = SystemClock.elapsedRealtime()
        stop.set(true)
        thread.join(END_TIMEOUT_MS)
        record("inprocess_runaway_cooperative_stop_ms", SystemClock.elapsedRealtime() - asked)
        record("inprocess_runaway_spins", spins.get())
        assertTrue("the cooperative stop did not work either", !thread.isAlive)
    }

    // ------------------------------------------------------------- helpers

    /** The memory of every process in a group: PSS and RSS, in KiB, from /proc. */
    private fun memory(group: Int?): String {
        if (group == null) return "unknown"
        val members = groupMembers(group)
        var pss = 0L
        var rss = 0L
        for (pid in members) {
            pss += pssKib(pid)
            rss += statusKib(pid, "VmRSS:")
        }
        return "pss_kib=$pss rss_kib=$rss processes=${members.size}"
    }

    private fun pssKib(pid: Int): Long {
        val rollup = File("/proc/$pid/smaps_rollup")
        val rows = try {
            if (rollup.exists()) rollup.readLines() else File("/proc/$pid/smaps").readLines()
        } catch (gone: IOException) {
            return 0L
        }
        return rows.filter { it.startsWith("Pss:") }.sumOf { kib(it) }
    }

    private fun statusKib(pid: Int, key: String): Long =
        try {
            File("/proc/$pid/status").readLines().firstOrNull { it.startsWith(key) }?.let { kib(it) } ?: 0L
        } catch (gone: IOException) {
            0L
        }

    private fun kib(line: String): Long = line.substringAfter(':').trim().removeSuffix("kB").trim().toLongOrNull() ?: 0L

    private fun groupMembers(group: Int): List<Int> =
        ownProcesses().filter { pid -> stat(pid)?.getOrNull(2)?.toIntOrNull() == group }

    /** The app's processes (its user id's), zombies aside. */
    private fun ownProcesses(): Set<Int> {
        val uid = Os.getuid().toString()
        return File("/proc").listFiles().orEmpty().mapNotNull { it.name.toIntOrNull() }
            .filter { pid -> uidOf(pid) == uid }
            .filter { pid -> stat(pid)?.getOrNull(0)?.firstOrNull() != 'Z' }
            .toSet()
    }

    private fun uidOf(pid: Int): String? =
        try {
            File("/proc/$pid/status").readLines().firstOrNull { it.startsWith("Uid:") }
                ?.substringAfter(':')?.trim()?.split(Regex("\\s+"))?.firstOrNull()
        } catch (gone: Exception) {
            null
        }

    /** /proc/<pid>/stat after its command name: state, parent, group, ... */
    private fun stat(pid: Int): List<String>? =
        try {
            val content = File("/proc/$pid/stat").readText()
            content.substring(content.lastIndexOf(')') + 2).split(' ')
        } catch (gone: Exception) {
            null
        }

    /** The launcher's process group, once it has written it (it does so at once). */
    private fun groupOf(host: NodeHost): Int? {
        val deadline = SystemClock.elapsedRealtime() + END_TIMEOUT_MS
        while (SystemClock.elapsedRealtime() < deadline) {
            host.group()?.let { return it }
            SystemClock.sleep(POLL_MS)
        }
        return null
    }

    /** Waits for [group] to have no process left, at most [END_TIMEOUT_MS]. */
    private fun awaitGone(group: Int?) {
        if (group == null) return
        val deadline = SystemClock.elapsedRealtime() + END_TIMEOUT_MS
        while (groupMembers(group).isNotEmpty() && SystemClock.elapsedRealtime() < deadline) SystemClock.sleep(POLL_MS)
    }

    private fun spread(micros: LongArray): String {
        val sorted = micros.clone()
        sorted.sort()
        return "n=${sorted.size} p50=${rank(sorted, 0.50)} p95=${rank(sorted, 0.95)} max=${sorted.lastOrNull() ?: 0}"
    }

    private fun rank(sorted: LongArray, quantile: Double): Long {
        if (sorted.isEmpty()) return 0
        val index = Math.ceil(quantile * sorted.size).toInt() - 1
        return sorted[index.coerceIn(0, sorted.size - 1)]
    }

    /**
     * Candidate (a)'s host process: the launcher, the runtime's node, and a
     * script that answers one JSON object per line. Everything the spike
     * needs and nothing an extension would get.
     */
    private class NodeHost private constructor(
        val session: SessionRegistry.Session,
        private val writer: OutputStreamWriter,
        private val answers: LinkedBlockingQueue<String>,
        val startMs: Long,
        val nodeVersion: String,
        val childPid: Int,
    ) {
        private val ids = AtomicLong()

        fun group(): Int? = session.group()

        fun send(message: JSONObject) {
            writer.write(message.toString())
            writer.write("\n")
            writer.flush()
        }

        /** A call and its round trip in microseconds; fails when no answer comes. */
        fun call(method: String, params: JSONObject, timeoutMs: Long = ExtensionHostTest.CALL_TIMEOUT_MS): Pair<JSONObject, Long> {
            val started = System.nanoTime()
            val answer = callOrNull(method, params, timeoutMs)
                ?: throw AssertionError("the host did not answer $method within $timeoutMs ms")
            return answer to (System.nanoTime() - started) / 1_000L
        }

        fun callOrNull(method: String, params: JSONObject, timeoutMs: Long = ExtensionHostTest.CALL_TIMEOUT_MS): JSONObject? {
            val id = ids.incrementAndGet()
            send(JSONObject().put("id", id).put("method", method).put("params", params))
            val deadline = SystemClock.elapsedRealtime() + timeoutMs
            while (SystemClock.elapsedRealtime() < deadline) {
                val line = answers.poll(ExtensionHostTest.POLL_MS, TimeUnit.MILLISECONDS) ?: continue
                val message = try {
                    JSONObject(line)
                } catch (notJson: Exception) {
                    continue
                }
                if (message.optLong("id") == id) return message.optJSONObject("result") ?: message
            }
            return null
        }

        /** The launcher's outcome, once it wrote one. */
        fun awaitEnd(timeoutMs: Long): LauncherStatus? {
            val deadline = SystemClock.elapsedRealtime() + timeoutMs
            while (SystemClock.elapsedRealtime() < deadline) {
                val status = LauncherStatus.read(session.statusFile)
                if (status?.reason != null) return status
                SystemClock.sleep(ExtensionHostTest.POLL_MS)
            }
            return LauncherStatus.read(session.statusFile)
        }

        fun close() {
            session.end(EndReason.ENDED)
            try {
                session.process.waitFor(ExtensionHostTest.END_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            } catch (interrupted: InterruptedException) {
                Thread.currentThread().interrupt()
            }
            ExtensionHostTest.runtimeSessions().finished(session)
            try {
                writer.close()
            } catch (ignored: IOException) {
                // The process is gone; nothing to flush to.
            }
        }

        companion object {
            /** Starts the script under the launcher, and waits for its ready line. */
            fun start(heapCapMb: Int): NodeHost {
                val commands = ExtensionHostTest.runtimeCommands()
                val environment = commands.environment
                environment.prepare()
                val directory = ExtensionHostTest.workspace()
                val script = File(directory, ExtensionHostTest.SCRIPT_NAME)
                script.writeText(ExtensionHostTest.SCRIPT)
                val node = File(environment.bin, "node")
                if (!node.exists()) throw AssertionError("the runtime has no node at $node")
                val launcher = File(ExtensionHostTest.launcherDirectory(), ExtensionHostTest.LAUNCHER)
                if (!launcher.isFile) throw AssertionError("the launcher is missing: $launcher")
                val state = File(environment.root, "codeforge/extension-spike").apply { mkdirs() }
                val status = File.createTempFile("ext-", ".status", state)
                val command = listOf(
                    launcher.absolutePath,
                    "--status", status.absolutePath,
                    "--grace", ExtensionHostTest.runtimeSessions().graceMs.toString(),
                ) + SessionLimits.SESSION.arguments() + listOf("--", node.absolutePath, script.absolutePath)
                val builder = ProcessBuilder(command).directory(directory)
                builder.environment().clear()
                builder.environment().putAll(environment.variables(directory))
                if (heapCapMb > 0) builder.environment()["NODE_OPTIONS"] = "--max-old-space-size=$heapCapMb"
                val started = SystemClock.elapsedRealtime()
                val process = builder.start()
                val session = ExtensionHostTest.runtimeSessions().register(process, status, "extension-spike", 0L, SessionKind.COMMAND)
                val answers = LinkedBlockingQueue<String>()
                val reader = BufferedReader(InputStreamReader(process.inputStream, Charsets.UTF_8))
                Thread({
                    try {
                        while (true) {
                            val line = reader.readLine() ?: break
                            answers.put(line)
                        }
                    } catch (closed: IOException) {
                        // The process ended: the reader is done.
                    } catch (interrupted: InterruptedException) {
                        Thread.currentThread().interrupt()
                    }
                }, "extension-spike-stdout").apply { isDaemon = true }.start()
                val deadline = SystemClock.elapsedRealtime() + ExtensionHostTest.START_TIMEOUT_MS
                var ready: JSONObject? = null
                while (ready == null && SystemClock.elapsedRealtime() < deadline) {
                    val line = answers.poll(ExtensionHostTest.POLL_MS, TimeUnit.MILLISECONDS) ?: continue
                    ready = try {
                        JSONObject(line).takeIf { it.has("ready") }
                    } catch (notJson: Exception) {
                        null
                    }
                }
                val first = ready ?: throw AssertionError("the host did not become ready within ${ExtensionHostTest.START_TIMEOUT_MS} ms")
                return NodeHost(
                    session = session,
                    writer = OutputStreamWriter(process.outputStream, Charsets.UTF_8),
                    answers = answers,
                    startMs = SystemClock.elapsedRealtime() - started,
                    nodeVersion = first.optString("node"),
                    childPid = first.optInt("pid"),
                )
            }
        }
    }

    /**
     * Candidate (b)'s page: a WebView with a bridge, as the editor's and the
     * terminal's pages have. Created and driven on the main thread, as every
     * WebView must be.
     */
    private class Page private constructor(val name: String, val view: WebView, private val bridge: PageBridge) {
        var readyMs: Long = 0
            private set

        /** A round trip through the bridge, in microseconds. */
        fun call(n: Int): Long {
            val started = System.nanoTime()
            onMain { view.evaluateJavascript("window.cfCall($n)", null) }
            bridge.answers.poll(ExtensionHostTest.CALL_TIMEOUT_MS, TimeUnit.MILLISECONDS)
                ?: throw AssertionError("$name: the page did not answer within ${ExtensionHostTest.CALL_TIMEOUT_MS} ms")
            return (System.nanoTime() - started) / 1_000L
        }

        @Suppress("NewApi")
        fun renderer(): android.webkit.WebViewRenderProcess? = onMainGet { view.webViewRenderProcess }

        fun awaitRenderProcessGone(timeoutMs: Long): Boolean = bridge.gone.await(timeoutMs, TimeUnit.MILLISECONDS)

        fun close() {
            onMain {
                view.stopLoading()
                view.destroy()
            }
        }

        companion object {
            fun open(context: Context, name: String): Page {
                val bridge = PageBridge()
                val started = SystemClock.elapsedRealtime()
                val view = onMainGet {
                    val created = WebView(context)
                    created.settings.javaScriptEnabled = true
                    created.addJavascriptInterface(bridge, "cfBridge")
                    created.webViewClient = object : WebViewClient() {
                        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                            bridge.gone.countDown()
                            return true // The app survives this page's renderer.
                        }
                    }
                    created.loadDataWithBaseURL(null, ExtensionHostTest.PAGE, "text/html", "utf-8", null)
                    created
                }
                val ready = bridge.answers.poll(ExtensionHostTest.START_TIMEOUT_MS, TimeUnit.MILLISECONDS)
                    ?: throw AssertionError("$name: the page did not become ready within ${ExtensionHostTest.START_TIMEOUT_MS} ms")
                check(ready == "ready") { "$name: the page said \"$ready\"" }
                val page = Page(name, view, bridge)
                page.readyMs = SystemClock.elapsedRealtime() - started
                return page
            }

            private fun onMain(block: () -> Unit) {
                InstrumentationRegistry.getInstrumentation().runOnMainSync(block)
            }

            @Suppress("UNCHECKED_CAST")
            private fun <T> onMainGet(block: () -> T): T {
                var value: Any? = null
                InstrumentationRegistry.getInstrumentation().runOnMainSync { value = block() }
                return value as T
            }
        }
    }

    companion object {
        private const val TAG = "CodeForgeRuntimeGate"
        private const val REPORT = "extension-host-report.txt"
        private const val LAUNCHER = "libcodeforge-spawn.so"
        private const val SCRIPT_NAME = "extension-host-spike.js"

        /** Calls per measurement: enough for a p95 that means something. */
        private const val ROUND_TRIPS = 200
        private const val PAYLOAD_ROUND_TRIPS = 50
        private const val PAYLOAD_BYTES = 64 * 1024

        /** node's old-space cap for an extension host, as LspHost caps a server. */
        private const val HEAP_CAP_MB = 64
        private const val HOLD_MIB = 16
        private const val BEYOND_CAP_MIB = 512

        private const val START_TIMEOUT_MS = 60_000L
        private const val CALL_TIMEOUT_MS = 30_000L
        private const val CAP_TIMEOUT_MS = 60_000L
        private const val END_TIMEOUT_MS = 30_000L
        private const val GONE_TIMEOUT_MS = 20_000L
        private const val SETTLE_MS = 500L
        private const val SPIN_MS = 1_000L
        private const val SPIN_PING_MS = 2_000L
        private const val POLL_MS = 50L

        /**
         * The spike's host script: one JSON object per line in, one out. It
         * is not an extension API — it is the smallest thing that can be
         * timed honestly.
         */
        private val SCRIPT = """
            'use strict';
            const v8 = require('v8');
            const held = [];
            function memory() {
              const usage = process.memoryUsage();
              return {
                rssKib: Math.round(usage.rss / 1024),
                heapTotalKib: Math.round(usage.heapTotal / 1024),
                heapUsedKib: Math.round(usage.heapUsed / 1024),
                externalKib: Math.round(usage.external / 1024),
                heapLimitKib: Math.round(v8.getHeapStatistics().heap_size_limit / 1024),
                nodeOptions: process.env.NODE_OPTIONS || 'unset',
              };
            }
            function reply(id, result) {
              process.stdout.write(JSON.stringify({ id: id, result: result }) + '\n');
            }
            function handle(line) {
              let message;
              try { message = JSON.parse(line); } catch (error) { return; }
              const params = message.params || {};
              switch (message.method) {
                case 'ping':
                  reply(message.id, { pong: params.n });
                  break;
                case 'echo':
                  reply(message.id, { bytes: (params.text || '').length });
                  break;
                case 'memory':
                  reply(message.id, memory());
                  break;
                case 'hold': {
                  // A mebibyte of doubles each, filled, so the pages are
                  // really there: 131072 x 8 bytes in V8's old space. The
                  // first run of this spike asked for strings instead, and
                  // V8 answered with ropes — 528 "mebibyte" strings that
                  // cost 5.5 MiB and never touched a page. A Buffer would
                  // be the opposite mistake: allocated outside the heap,
                  // where --max-old-space-size cannot see it at all.
                  const mib = params.mib || 0;
                  let refused = '';
                  try {
                    for (let i = 0; i < mib; i++) held.push(new Array(131072).fill(i + 0.5));
                  } catch (error) {
                    refused = String(error && error.message).slice(0, 80);
                  }
                  reply(message.id, Object.assign({ heldMib: held.length, refused: refused }, memory()));
                  break;
                }
                case 'spin':
                  for (;;) {}
                case 'exit':
                  process.exit(0);
                  break;
                default:
                  reply(message.id, { error: 'no such method' });
              }
            }
            let buffered = '';
            process.stdin.setEncoding('utf8');
            process.stdin.on('data', (chunk) => {
              buffered += chunk;
              let at;
              while ((at = buffered.indexOf('\n')) >= 0) {
                const line = buffered.slice(0, at);
                buffered = buffered.slice(at + 1);
                handle(line);
              }
            });
            process.stdout.write(JSON.stringify({ ready: true, pid: process.pid, node: process.version }) + '\n');
        """.trimIndent()

        /** Candidate (b)'s page: a bridge, a reply, and nothing else. */
        private val PAGE = """
            <!doctype html><html><head><meta charset="utf-8"></head><body><script>
            window.cfCall = function (n) { cfBridge.answer('pong:' + n); };
            cfBridge.answer('ready');
            </script></body></html>
        """.trimIndent()

        private var installed: RuntimeCommands? = null
        private var workspaceDir: File? = null
        private var launcherDir: String? = null

        private fun runtimeSessions(): SessionRegistry = runtimeCommands().sessions

        private fun workspace(): File {
            runtimeCommands()
            return workspaceDir!!
        }

        private fun launcherDirectory(): String {
            runtimeCommands()
            return launcherDir!!
        }

        /** The payload installed once for the class, in a root of its own. */
        @Synchronized
        fun runtimeCommands(): RuntimeCommands {
            installed?.let { return it }
            val context = InstrumentationRegistry.getInstrumentation().targetContext
            val root = File(context.filesDir, "runtime-gate/extensions")
            root.deleteRecursively()
            val rootfs = File(root, "rootfs")
            val prefix = File(rootfs, "data/data/com.termux/files/usr")
            val config = HarnessConfig.Builder()
                .workspace(File(root, "workspace"))
                .home(File(root, "home"))
                .prefix(prefix)
                .rootfs(rootfs)
                .toolDirectory(File(prefix, "bin"))
                .libraryDirectory(File(prefix, "lib"))
                .nativeLibraryDirectory(File(context.applicationInfo.nativeLibraryDir))
                .build()
            val runtime = SealedRuntime(AssetPayloadSource(context), config)
            if (runtime.payload() == null) throw AssertionError("this APK carries no payload")
            runtime.install(null)
            val created = RuntimeCommands.create(
                config = config,
                killGroup = { group -> Os.kill(-group, OsConstants.SIGKILL) },
                projects = File(root, "projects").apply { mkdirs() },
            )
            workspaceDir = File(root, "workspace").apply { mkdirs() }
            launcherDir = context.applicationInfo.nativeLibraryDir
            installed = created
            return created
        }

        /** The class's runtime root goes once its tests are done. */
        @JvmStatic
        @AfterClass
        fun removeTheRuntime() {
            val context = InstrumentationRegistry.getInstrumentation().targetContext
            installed?.sessions?.endAll(EndReason.ENDED)
            File(context.filesDir, "runtime-gate/extensions").deleteRecursively()
            installed = null
            workspaceDir = null
            launcherDir = null
        }
    }
}

/**
 * The hidden page's doorway, as the editor's and the terminal's pages have
 * one. A public class of its own: WebView injects it by reflection, and a
 * private class's methods are out of its reach.
 */
class PageBridge {
    val answers = LinkedBlockingQueue<String>()

    /** Counted down by WebViewClient.onRenderProcessGone: this page's renderer died. */
    val gone = CountDownLatch(1)

    @JavascriptInterface
    fun answer(text: String) {
        answers.put(text)
    }
}
