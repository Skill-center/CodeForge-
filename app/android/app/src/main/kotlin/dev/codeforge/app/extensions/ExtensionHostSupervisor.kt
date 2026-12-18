package dev.codeforge.app.extensions

import dev.codeforge.app.runtime.ProcessMemory
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** How a request to the host ended, for the one who asked. */
sealed interface HostOutcome {
    /** The host answered; [value] is its JSON value, null for none. */
    data class Done(val value: Any?) : HostOutcome

    /**
     * The request failed: a protocol code the host sent, or one of the
     * supervisor's own: `timeout` (the host was ended for it),
     * `unavailable` (no host runs, or it ended under the request), or
     * `unknown_extension` (the app never loaded it).
     */
    data class Failed(val code: String, val message: String) : HostOutcome
}

/** What the app answers an extension's API call with. */
sealed interface ApiAnswer {
    data class Value(val value: Any?) : ApiAnswer

    data class Refused(val code: String, val message: String) : ApiAnswer
}

/**
 * The app's side of the v1 API (EXTENSION_API §5). It checks the extension's
 * grant, then answers, possibly later and from any thread. It is called on
 * the supervisor's thread, so it must not block.
 */
fun interface ApiGate {
    fun call(extensionId: String, method: String, params: Map<String, Any?>, answer: (ApiAnswer) -> Unit)
}

/** What the supervisor tells the app about the host. Called on the supervisor's thread. */
sealed interface HostEvent {
    /**
     * The host ended. [reason] is `timeout`, `memory`, `stopped`, or how its
     * process ended (`exited`, `signaled`, `lost`, ...). [extensionId] is the
     * extension whose request was in flight, when there was one.
     */
    data class Ended(val reason: String, val extensionId: String?, val detail: String?, val stderr: String) : HostEvent

    /** Something the host did that the protocol refused: logged, never fatal. */
    data class Notice(val message: String) : HostEvent
}

/** Starting a host: its process, or why none started. */
sealed interface HostLaunch {
    class Started(val transport: HostTransport) : HostLaunch

    class Failed(val message: String) : HostLaunch
}

/**
 * Runs the extension host (Phase 8 W5; ADR-0017, EXTENSION_API §6–7): one
 * host for every extension, started on the first request that needs it and
 * not with the app. Every state change happens on one thread, so the
 * requests, their answers, the timers and the memory sampler never race.
 *
 *   * A request names its extension. Its answer comes back by id, or it
 *     times out ([ExtensionHostLimits]): a host that does not answer in time
 *     is ended with its whole tree, and the extension in flight is named.
 *   * A host that ends by itself, or is ended for memory or a timeout, fails
 *     the requests it had with `unavailable`. The next request starts a new
 *     one, and the extensions it needs are loaded again, from the sources the
 *     app gave. An unplanned restart takes the [RestartBudget]: past it, the
 *     extensions stay off and the request says why.
 *   * An API call the host makes goes to [gate]. What the host sends is
 *     checked by [HostProtocol] first; a refused line is noticed and dropped.
 *   * [stop] ends the host, for a reason the user gave, and does not count
 *     against the budget.
 */
class ExtensionHostSupervisor(
    private val launch: () -> HostLaunch,
    private val gate: ApiGate,
    private val events: (HostEvent) -> Unit,
    private val limits: ExtensionHostLimits = ExtensionHostLimits(),
    private val budget: RestartBudget = RestartBudget(ExtensionHostLimits.RESTART_WINDOW_MS, ExtensionHostLimits.MAX_RESTARTS),
    private val memory: (Int) -> Long? = { group -> ProcessMemory.ofGroup(group)?.pssKib },
) {
    private val executor = ScheduledThreadPoolExecutor(1) { task ->
        Thread(task, "codeforge-ext-host").apply { isDaemon = true }
    }.apply { removeOnCancelPolicy = true }

    /** The source the app gave each loaded extension. */
    private val sources = HashMap<String, String>()

    /** The running host, or null. Touched only on the executor. */
    private var host: Live? = null

    /** True once a host ended by itself or was ended for a fault: its successor takes the budget. */
    private var restarting = false

    /** Loads [extensionId]'s [source]. The host gets it on the next request that needs it. */
    fun load(extensionId: String, source: String) = onExecutor {
        sources[extensionId] = source
        host?.forget(extensionId)
    }

    /** Forgets [extensionId]: its source, and the host's copy of it. */
    fun unload(extensionId: String) = onExecutor {
        sources.remove(extensionId)
        host?.forget(extensionId)
    }

    /** Activates [extensionId] (starting the host if needed), then runs [commandId] in it. */
    fun command(extensionId: String, commandId: String, done: (HostOutcome) -> Unit) = onExecutor {
        val source = sources[extensionId]
        if (source == null) {
            done(HostOutcome.Failed("unknown_extension", "$extensionId is not loaded"))
        } else {
            when (val state = running()) {
                is Running.Down -> done(state.failed)
                is Running.Up -> state.live.activate(extensionId, source) { outcome ->
                    if (outcome is HostOutcome.Failed) {
                        done(outcome)
                    } else {
                        state.live.request(
                            "ext.command",
                            mapOf("extensionId" to extensionId, "commandId" to commandId),
                            limits.commandMs,
                            extensionId,
                            done,
                        )
                    }
                }
            }
        }
    }

    /**
     * Activates [extensionId] in the running host (starting one when none
     * runs) and answers with what it registered: `{commands, views}`.
     */
    fun activate(extensionId: String, done: (HostOutcome) -> Unit) = onExecutor {
        val source = sources[extensionId]
        if (source == null) {
            done(HostOutcome.Failed("unknown_extension", "$extensionId is not loaded"))
        } else {
            when (val state = running()) {
                is Running.Down -> done(state.failed)
                is Running.Up -> state.live.activate(extensionId, source, done)
            }
        }
    }

    /** Asks an active extension for the lines of one of its views. */
    fun view(extensionId: String, viewId: String, done: (HostOutcome) -> Unit) = onExecutor {
        val live = host
        if (live == null || extensionId !in live.active) {
            done(HostOutcome.Failed("not_active", "$extensionId is not active"))
        } else {
            live.request("ext.view", mapOf("extensionId" to extensionId, "viewId" to viewId), limits.commandMs, extensionId, done)
        }
    }

    /** Tells an active extension about a file change its watch matched. */
    fun fileEvent(extensionId: String, glob: String, path: String, kind: String, done: (HostOutcome) -> Unit) = onExecutor {
        val live = host
        if (live == null || extensionId !in live.active) {
            done(HostOutcome.Failed("not_active", "$extensionId is not active"))
        } else {
            live.request(
                "ext.event",
                mapOf("extensionId" to extensionId, "glob" to glob, "path" to path, "kind" to kind),
                limits.commandMs,
                extensionId,
                done,
            )
        }
    }

    /** Ends the host now, with its tree. Not a fault: the budget does not count it. */
    fun stop() = onExecutor {
        host?.let { retire(it, "stopped", null, "the app stopped the host", restartable = false) }
    }

    private fun onExecutor(block: () -> Unit) {
        executor.execute { block() }
    }

    // ------------------------------------------------------------ the host

    private sealed interface Running {
        class Up(val live: Live) : Running

        class Down(val failed: HostOutcome.Failed) : Running
    }

    /** The running host, starting one when there is none; or why none can start. */
    private fun running(): Running {
        host?.let { return Running.Up(it) }
        if (restarting && !budget.allow()) {
            return Running.Down(
                HostOutcome.Failed(
                    "unavailable",
                    "the extension host restarted ${budget.count()} times in ten minutes; its extensions stay off until then",
                ),
            )
        }
        return when (val started = launch()) {
            is HostLaunch.Failed -> {
                restarting = true
                Running.Down(HostOutcome.Failed("unavailable", started.message))
            }
            is HostLaunch.Started -> {
                val live = Live(started.transport)
                host = live
                restarting = false
                live.begin()
                startSampling(live)
                Running.Up(live)
            }
        }
    }

    /** One host process, and the requests in flight to it. Touched only on the executor. */
    private inner class Live(val transport: HostTransport) {
        val loaded = HashSet<String>()
        val active = HashSet<String>()
        private val pending = HashMap<Long, Pending>()
        private var nextId = 1L

        /** Cleared once it is ended, so nothing more is sent to it. */
        var alive = true
            private set

        var sampler: ScheduledFuture<*>? = null

        val connection = HostConnection(transport) { line -> executor.execute { handleLine(this, line) } }

        /** Starts its pipes, and the thread that waits for its end. */
        fun begin() {
            connection.start()
            Thread({
                val exit = transport.await()
                executor.execute { processGone(this, exit) }
            }, "codeforge-ext-host-wait").apply {
                isDaemon = true
                start()
            }
        }

        /** Makes [extensionId] ready to run: loaded, then activated. */
        fun activate(extensionId: String, source: String, done: (HostOutcome) -> Unit) {
            if (extensionId in active) {
                done(HostOutcome.Done(null))
            } else if (extensionId !in loaded) {
                request(
                    "ext.load",
                    mapOf("extensionId" to extensionId, "source" to source),
                    limits.loadMs,
                    extensionId,
                ) { outcome ->
                    if (outcome is HostOutcome.Failed) {
                        done(outcome)
                    } else {
                        loaded.add(extensionId)
                        activate(extensionId, source, done)
                    }
                }
            } else {
                request("ext.activate", mapOf("extensionId" to extensionId), limits.activateMs, extensionId) { outcome ->
                    if (outcome is HostOutcome.Done) active.add(extensionId)
                    done(outcome)
                }
            }
        }

        /** Forgets [extensionId] in the host: it is loaded again before its next use. */
        fun forget(extensionId: String) {
            loaded.remove(extensionId)
            active.remove(extensionId)
            if (alive) connection.send(HostProtocol.line(nextId++, "ext.unload", mapOf("extensionId" to extensionId)))
        }

        /**
         * Sends a request and calls [done] with its answer. A request that is
         * not answered within [timeoutMs] ends the host, and fails with
         * `timeout`; the others in flight fail with `unavailable`.
         */
        fun request(
            type: String,
            payload: Map<String, Any?>,
            timeoutMs: Long,
            extensionId: String?,
            done: (HostOutcome) -> Unit,
        ) {
            if (!alive) {
                done(HostOutcome.Failed("unavailable", "the extension host ended"))
                return
            }
            val id = nextId++
            val entry = Pending(extensionId, done)
            pending[id] = entry
            entry.timer = executor.schedule(
                Runnable { timedOut(this, id, type) },
                timeoutMs,
                TimeUnit.MILLISECONDS,
            )
            if (!connection.send(HostProtocol.line(id, type, payload))) {
                pending.remove(id)
                entry.timer?.cancel(false)
                done(HostOutcome.Failed("unavailable", "the extension host stopped taking messages"))
            }
        }

        fun takeAnswer(id: Long): Pending? = pending.remove(id)?.also { it.timer?.cancel(false) }

        /** Fails every request in flight with [code] and [message]. */
        fun failAll(code: String, message: String) {
            val waiting = pending.values.toList()
            pending.clear()
            for (entry in waiting) {
                entry.timer?.cancel(false)
                entry.done(HostOutcome.Failed(code, message))
            }
        }

        /** The extension of the oldest request in flight, if one is. */
        fun inFlight(): String? = pending.values.firstOrNull()?.extensionId

        /** Marks it ended, and says so to the requests it had. */
        fun markEnded() {
            alive = false
            sampler?.cancel(false)
        }
    }

    private class Pending(val extensionId: String?, val done: (HostOutcome) -> Unit) {
        var timer: ScheduledFuture<*>? = null
    }

    /**
     * The request [id] ran past its limit: the host is ended, and the request
     * fails with `timeout`. The host's event comes before any answer, so a
     * caller that sees the answer also sees why the host ended.
     */
    private fun timedOut(live: Live, id: Long, type: String) {
        val entry = live.takeAnswer(id) ?: return
        retire(live, "timeout", entry.extensionId, "$type took longer than its limit", restartable = true)
        entry.done(HostOutcome.Failed("timeout", "$type took longer than its limit"))
    }

    /**
     * Ends [live] for [reason]: the host is no longer [host], its requests
     * fail, its tree is ended, and [events] hears why.
     */
    private fun retire(live: Live, reason: String, extensionId: String?, detail: String?, restartable: Boolean) {
        if (!live.alive) return
        live.markEnded()
        if (host === live) host = null
        if (restartable) restarting = true
        events(HostEvent.Ended(reason, extensionId, detail, live.connection.stderrTail()))
        live.failAll("unavailable", "the extension host ended: $reason")
        live.transport.end()
    }

    /** The host's process has ended, by itself or as [retire] ended it. */
    private fun processGone(live: Live, exit: HostExit) {
        if (live.alive) {
            val culprit = live.inFlight()
            live.markEnded()
            if (host === live) host = null
            restarting = true
            events(
                HostEvent.Ended(
                    exit.reason,
                    culprit,
                    "its launcher reported ${exit.reason}" + (exit.signal?.let { ", signal $it" } ?: ""),
                    live.connection.stderrTail(),
                ),
            )
            live.failAll("unavailable", "the extension host ended (${exit.reason})")
        }
        live.transport.release()
    }

    private fun startSampling(live: Live) {
        live.sampler = executor.scheduleWithFixedDelay(
            Runnable { sample(live) },
            limits.sampleEveryMs,
            limits.sampleEveryMs,
            TimeUnit.MILLISECONDS,
        )
    }

    /** Reads the host's tree; past the cap, the host is ended. */
    private fun sample(live: Live) {
        if (!live.alive) return
        try {
            val group = live.transport.group() ?: return
            val pssKib = memory(group) ?: return
            if (pssKib > limits.memoryCapKib) {
                retire(
                    live,
                    "memory",
                    live.inFlight(),
                    "its tree holds $pssKib KiB, past ${limits.memoryCapKib} KiB",
                    restartable = true,
                )
            }
        } catch (failure: RuntimeException) {
            // A process that went away between the listing and the read: the next sample reads again.
        }
    }

    // ------------------------------------------------------ what it sends

    private fun handleLine(live: Live, line: HostLine) {
        if (!live.alive) return
        when (line) {
            is HostLine.Overlong -> events(HostEvent.Notice("the extension host wrote a line over 2 MiB; it was dropped"))
            is HostLine.Text -> when (val checked = HostProtocol.checkLine(line.text, HostSide.HOST)) {
                is HostChecked.Refused -> {
                    events(HostEvent.Notice("the extension host sent a refused message: ${checked.code}"))
                    checked.id?.let { reply(live, it, ApiAnswer.Refused(checked.code, checked.message)) }
                }
                is HostChecked.Accepted -> if (checked.type == HostProtocol.RESPONSE) {
                    answer(live, checked)
                } else {
                    apiCall(live, checked)
                }
            }
        }
    }

    private fun answer(live: Live, accepted: HostChecked.Accepted) {
        val entry = live.takeAnswer(accepted.id) ?: return
        val payload = accepted.payload
        if (payload["ok"] == true) {
            entry.done(HostOutcome.Done(payload["value"]))
        } else {
            val error = HostProtocol.objectOf(payload["error"])
            val code = error?.get("code") as? String ?: "internal"
            val message = error?.get("message") as? String ?: ""
            entry.done(HostOutcome.Failed(code, message))
        }
    }

    private fun apiCall(live: Live, accepted: HostChecked.Accepted) {
        val payload = accepted.payload
        val extensionId = payload["extensionId"] as String
        val method = payload["method"] as String
        val params = HostProtocol.objectOf(payload["params"]) ?: emptyMap()
        // The host runs every extension in one process: a call may only speak for one it loaded.
        if (extensionId !in live.loaded) {
            reply(live, accepted.id, ApiAnswer.Refused("unknown_extension", "$extensionId is not loaded in this host"))
            return
        }
        try {
            gate.call(extensionId, method, params) { answer ->
                executor.execute { reply(live, accepted.id, answer) }
            }
        } catch (failure: RuntimeException) {
            reply(live, accepted.id, ApiAnswer.Refused("internal", "the app failed the call: ${failure.message}"))
        }
    }

    private fun reply(live: Live, id: Long, answer: ApiAnswer) {
        if (!live.alive) return
        val payload: Map<String, Any?> = when (answer) {
            is ApiAnswer.Value -> if (HostProtocol.isJson(answer.value)) {
                mapOf("ok" to true, "value" to answer.value)
            } else {
                refusal("internal", "the app answered with a value that is not JSON")
            }
            is ApiAnswer.Refused -> refusal(answer.code, answer.message)
        }
        live.connection.send(HostProtocol.line(id, HostProtocol.RESPONSE, payload))
    }

    private fun refusal(code: String, message: String): Map<String, Any?> {
        val known = if (code in HostProtocol.ERROR_CODES) code else "internal"
        return mapOf("ok" to false, "error" to mapOf("code" to known, "message" to message.take(HostProtocol.MAX_ERROR_CHARS)))
    }
}
