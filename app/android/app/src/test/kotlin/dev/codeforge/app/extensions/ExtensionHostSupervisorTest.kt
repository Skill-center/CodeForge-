package dev.codeforge.app.extensions

import dev.codeforge.app.search.MiniJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.BufferedReader
import java.io.ByteArrayInputStream
import java.io.InputStream
import java.io.InputStreamReader
import java.io.OutputStream
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * The supervisor (Phase 8 W5) against a fake host that speaks the protocol
 * over in-memory pipes: its requests, its answers, its API calls, and every
 * way a host ends. The real host process is exercised on the phone (the
 * ext gate, PHASE_8 W6).
 */
class ExtensionHostSupervisorTest {
    private val id = "forge.demo"

    /** A byte pipe that blocks its reader until a byte comes, and closes cleanly. */
    private class Pipe : InputStream() {
        private val queue = LinkedBlockingQueue<Int>()
        private var ended = false

        val writer: OutputStream = object : OutputStream() {
            override fun write(b: Int) {
                queue.put(b and 0xff)
            }

            override fun close() {
                queue.put(END)
            }
        }

        override fun read(): Int {
            if (ended) return -1
            val byte = queue.take()
            if (byte == END) {
                ended = true
                return -1
            }
            return byte
        }

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
            if (length == 0) return 0
            val first = read()
            if (first < 0) return -1
            buffer[offset] = first.toByte()
            var count = 1
            while (count < length) {
                val next = queue.poll() ?: break
                if (next == END) {
                    ended = true
                    break
                }
                buffer[offset + count] = next.toByte()
                count++
            }
            return count
        }

        private companion object {
            const val END = -2
        }
    }

    /**
     * A host the test drives: [index] counts the hosts started, and [onLine]
     * sees each message the app sends it, with [FakeHost.reply] and
     * [FakeHost.send] to answer or ask.
     */
    private class FakeHost(val index: Int, private val onLine: (Map<String, Any?>, FakeHost) -> Unit) : HostTransport {
        private val toHost = Pipe()
        private val fromHost = Pipe()
        private val exit = CompletableFuture<HostExit>()

        /** The types of the messages the app sent it, in order. */
        val received = CopyOnWriteArrayList<String>()

        @Volatile
        var ended = false
            private set

        override val stdin: OutputStream = toHost.writer
        override val stdout: InputStream = fromHost
        override val stderr: InputStream = ByteArrayInputStream(ByteArray(0))

        override fun group(): Int? = GROUP

        override fun await(): HostExit = exit.get()

        override fun end() {
            finish(HostExit("stopped", null, null))
        }

        override fun release() {
            // Nothing to free in a fake.
        }

        /** The host's process ends as [how] says, and its output closes. */
        fun finish(how: HostExit) {
            ended = true
            exit.complete(how)
            fromHost.writer.close()
        }

        fun serve() {
            Thread({
                try {
                    val reader = BufferedReader(InputStreamReader(toHost, Charsets.UTF_8))
                    while (true) {
                        val line = reader.readLine() ?: break
                        @Suppress("UNCHECKED_CAST")
                        val message = MiniJson.parse(line) as Map<String, Any?>
                        received.add(message["type"] as String)
                        onLine(message, this)
                    }
                } catch (ignored: Exception) {
                    // A test that failed to parse a line waits out its own timeout.
                }
            }, "fake-host-$index").apply {
                isDaemon = true
                start()
            }
        }

        fun reply(id: Long, payload: Map<String, Any?>) {
            send(HostProtocol.line(id, HostProtocol.RESPONSE, payload))
        }

        fun call(id: Long, type: String, payload: Map<String, Any?>) {
            send(HostProtocol.line(id, type, payload))
        }

        private fun send(line: String) {
            fromHost.writer.write(line.toByteArray(Charsets.UTF_8))
            fromHost.writer.flush()
        }

        companion object {
            const val GROUP = 4242
        }
    }

    private class Rig(
        val hosts: MutableList<FakeHost>,
        val events: MutableList<HostEvent>,
        val supervisor: ExtensionHostSupervisor,
    )

    private fun rig(
        handler: (Map<String, Any?>, FakeHost) -> Unit = this::standard,
        gate: ApiGate = ApiGate { _, _, _, answer -> answer(ApiAnswer.Refused("refused", "not granted")) },
        limits: ExtensionHostLimits = ExtensionHostLimits(sampleEveryMs = 60_000, loadMs = 2_000, activateMs = 2_000, commandMs = 2_000),
        budget: RestartBudget = RestartBudget(60_000, 3),
        memory: (Int) -> Long? = { null },
    ): Rig {
        val hosts = CopyOnWriteArrayList<FakeHost>()
        val events = CopyOnWriteArrayList<HostEvent>()
        val supervisor = ExtensionHostSupervisor(
            launch = {
                val host = FakeHost(hosts.size, handler)
                hosts.add(host)
                host.serve()
                HostLaunch.Started(host)
            },
            gate = gate,
            events = { events.add(it) },
            limits = limits,
            budget = budget,
            memory = memory,
        )
        return Rig(hosts, events, supervisor)
    }

    /** An extension that loads, activates and runs `py.count` and answers every request. */
    private fun standard(message: Map<String, Any?>, host: FakeHost) {
        val messageId = message["id"] as Long
        when (message["type"]) {
            "ext.load", "ext.unload" -> host.reply(messageId, mapOf("ok" to true))
            "ext.activate" -> host.reply(messageId, mapOf("ok" to true, "value" to mapOf("commands" to listOf("py.count"))))
            "ext.command" -> host.reply(messageId, mapOf("ok" to true, "value" to mapOf("lines" to 3L)))
            else -> Unit
        }
    }

    /** Asks the supervisor, and waits for the answer. */
    private fun await(ask: ((HostOutcome) -> Unit) -> Unit): HostOutcome {
        val answer = CompletableFuture<HostOutcome>()
        ask { answer.complete(it) }
        return answer.get(10, TimeUnit.SECONDS)
    }

    @Test
    fun aCommandRunsInTheHostAndItsValueComesBack() {
        val rig = rig()
        rig.supervisor.load(id, "codeforge.commands.register('py.count', () => 3);")

        val first = await { rig.supervisor.command(id, "py.count", it) }
        assertEquals(HostOutcome.Done(mapOf("lines" to 3L)), first)
        assertEquals(1, rig.hosts.size)
        assertEquals(listOf("ext.load", "ext.activate", "ext.command"), rig.hosts[0].received.toList())

        // The second command finds the host and the activation in place.
        assertEquals(HostOutcome.Done(mapOf("lines" to 3L)), await { rig.supervisor.command(id, "py.count", it) })
        assertEquals(listOf("ext.load", "ext.activate", "ext.command", "ext.command"), rig.hosts[0].received.toList())
    }

    @Test
    fun aCommandForAnExtensionThatWasNeverLoadedStartsNoHost() {
        val rig = rig()
        val outcome = await { rig.supervisor.command("forge.nobody", "py.count", it) }
        assertEquals(HostOutcome.Failed("unknown_extension", "forge.nobody is not loaded"), outcome)
        assertTrue(rig.hosts.isEmpty())
    }

    @Test
    fun anApiCallGoesThroughTheGateAndItsAnswerReachesTheExtension() {
        var command: Long? = null
        val asked = CopyOnWriteArrayList<Triple<String, String, Map<String, Any?>>>()
        val gate = ApiGate { extensionId, method, params, answer ->
            asked.add(Triple(extensionId, method, params))
            answer(ApiAnswer.Value("hello"))
        }
        val rig = rig(
            handler = { message, host ->
                val messageId = message["id"] as Long
                when (message["type"]) {
                    "ext.command" -> {
                        command = messageId
                        host.call(500L, "api.call", mapOf(
                            "extensionId" to id,
                            "method" to "workspace.readFile",
                            "params" to mapOf("path" to "a.txt"),
                        ))
                    }
                    "response" -> {
                        @Suppress("UNCHECKED_CAST")
                        val answer = message["payload"] as Map<String, Any?>
                        host.reply(command!!, mapOf("ok" to true, "value" to mapOf("read" to answer["value"])))
                    }
                    else -> standard(message, host)
                }
            },
            gate = gate,
        )
        rig.supervisor.load(id, "source")

        assertEquals(HostOutcome.Done(mapOf("read" to "hello")), await { rig.supervisor.command(id, "py.count", it) })
        assertEquals(listOf(Triple(id, "workspace.readFile", mapOf("path" to "a.txt"))), asked.toList())
    }

    @Test
    fun aCallThatRunsPastItsLimitEndsTheHostAndSaysWhy() {
        val rig = rig(
            handler = { message, host ->
                // Host 0 never answers a command; a later host answers all.
                if (host.index > 0 || message["type"] != "ext.command") standard(message, host)
            },
            limits = ExtensionHostLimits(sampleEveryMs = 60_000, loadMs = 2_000, activateMs = 2_000, commandMs = 200),
        )
        rig.supervisor.load(id, "source")

        assertEquals(HostOutcome.Failed("timeout", "ext.command took longer than its limit"), await { rig.supervisor.command(id, "py.count", it) })
        assertTrue(rig.hosts[0].ended)
        val ended = rig.events.filterIsInstance<HostEvent.Ended>().single()
        assertEquals("timeout", ended.reason)
        assertEquals(id, ended.extensionId)

        // The next call starts a new host, and loads the extension again into it.
        assertEquals(HostOutcome.Done(mapOf("lines" to 3L)), await { rig.supervisor.command(id, "py.count", it) })
        assertEquals(2, rig.hosts.size)
        assertEquals(listOf("ext.load", "ext.activate", "ext.command"), rig.hosts[1].received.toList())
    }

    @Test
    fun aHostThatDiesMidCallFailsItsCallsAndTheNextCallStartsAnother() {
        val rig = rig(handler = { message, host ->
            if (host.index == 0 && message["type"] == "ext.command") {
                host.finish(HostExit("signaled", null, 9))
            } else {
                standard(message, host)
            }
        })
        rig.supervisor.load(id, "source")

        assertEquals(HostOutcome.Failed("unavailable", "the extension host ended (signaled)"), await { rig.supervisor.command(id, "py.count", it) })
        val ended = rig.events.filterIsInstance<HostEvent.Ended>().single()
        assertEquals("signaled", ended.reason)
        assertEquals(id, ended.extensionId)

        assertEquals(HostOutcome.Done(mapOf("lines" to 3L)), await { rig.supervisor.command(id, "py.count", it) })
        assertEquals(2, rig.hosts.size)
    }

    @Test
    fun theRestartBudgetRefusesARestartPastItsLimit() {
        val rig = rig(
            handler = { message, host ->
                if (message["type"] == "ext.command") host.finish(HostExit("signaled", null, 11)) else standard(message, host)
            },
            budget = RestartBudget(windowMs = 60_000, max = 1),
        )
        rig.supervisor.load(id, "source")

        // The first host is not a restart; the second is the one restart the budget allows.
        await { rig.supervisor.command(id, "py.count", it) }
        await { rig.supervisor.command(id, "py.count", it) }
        assertEquals(2, rig.hosts.size)

        val refused = await { rig.supervisor.command(id, "py.count", it) } as HostOutcome.Failed
        assertEquals("unavailable", refused.code)
        assertTrue(refused.message, refused.message.contains("restarted"))
        assertEquals(2, rig.hosts.size)
    }

    @Test
    fun aHostOverItsMemoryCapIsEndedAndItsRequestsFail() {
        val rig = rig(
            handler = { message, host -> if (message["type"] != "ext.command") standard(message, host) },
            limits = ExtensionHostLimits(memoryCapKib = 256L * 1024, sampleEveryMs = 20, loadMs = 2_000, activateMs = 2_000, commandMs = 5_000),
            memory = { 300L * 1024 },
        )
        rig.supervisor.load(id, "source")

        assertEquals(HostOutcome.Failed("unavailable", "the extension host ended: memory"), await { rig.supervisor.command(id, "py.count", it) })
        val ended = rig.events.filterIsInstance<HostEvent.Ended>().single()
        assertEquals("memory", ended.reason)
        assertTrue(rig.hosts[0].ended)
    }

    @Test
    fun aLineTheProtocolRefusesIsNoticedAndTheCallStillAnswers() {
        val rig = rig(handler = { message, host ->
            if (message["type"] == "ext.command") {
                // Not a host message: an app request, refused as unknown_type.
                host.call(9L, "ext.spawn", emptyMap())
            }
            standard(message, host)
        })
        rig.supervisor.load(id, "source")

        assertEquals(HostOutcome.Done(mapOf("lines" to 3L)), await { rig.supervisor.command(id, "py.count", it) })
        assertTrue(rig.events.any { it is HostEvent.Notice && it.message.contains("unknown_type") })
    }

    @Test
    fun aStopEndsTheHostWithoutCountingAsARestart() {
        val rig = rig(budget = RestartBudget(60_000, 0))
        rig.supervisor.load(id, "source")
        assertEquals(HostOutcome.Done(mapOf("lines" to 3L)), await { rig.supervisor.command(id, "py.count", it) })

        rig.supervisor.stop()
        assertEquals(HostOutcome.Done(mapOf("lines" to 3L)), await { rig.supervisor.command(id, "py.count", it) })
        assertEquals(2, rig.hosts.size)
        assertNotNull(rig.events.firstOrNull { it is HostEvent.Ended && it.reason == "stopped" })
    }
}
