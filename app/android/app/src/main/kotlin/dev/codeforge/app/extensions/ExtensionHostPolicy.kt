package dev.codeforge.app.extensions

/**
 * The limits the extension host runs under (Phase 8 W5; ADR-0017,
 * docs/EXTENSION_API.md §5 and §7). These are the v1 values decided on
 * 2026-11-05. PHASE_8_PLAN line 71–72 measured about 50 MiB of PSS at rest,
 * 16 MiB of data costing 16 MiB, and a V8 heap cap that binds at a different
 * number than its flag. The arm64 phone confirms them at G6; a change there
 * is recorded in ADR-0017, not made quietly here.
 */
data class ExtensionHostLimits(
    /** Ends the host when its whole tree's PSS passes this, in KiB. */
    val memoryCapKib: Long = MEMORY_CAP_KIB,
    /** How often the tree's memory is read. */
    val sampleEveryMs: Long = SAMPLE_EVERY_MS,
    /**
     * Each request gets its own limit; a request past it ends the host.
     * Loading is the cheapest step, a command or a view may do real work.
     */
    val loadMs: Long = LOAD_MS,
    val activateMs: Long = ACTIVATE_MS,
    val commandMs: Long = COMMAND_MS,
    val viewMs: Long = VIEW_MS,
    val eventMs: Long = EVENT_MS,
) {
    companion object {
        /** Whole-tree PSS cap: the host, its extensions' data and what V8 holds outside its heap. */
        const val MEMORY_CAP_KIB = 256L * 1024

        const val SAMPLE_EVERY_MS = 2_000L
        const val LOAD_MS = 5_000L
        const val ACTIVATE_MS = 10_000L
        const val COMMAND_MS = 10_000L
        const val VIEW_MS = 10_000L
        const val EVENT_MS = 10_000L

        /** Commands, views and watches one extension may register. */
        const val MAX_COMMANDS = 100
        const val MAX_VIEWS = 20
        const val MAX_WATCHES = 20

        /**
         * V8's old space, a backstop only: PHASE_8_PLAN line 72 found the flag
         * binds at about 160 MiB for 64, so the whole-tree cap above is the
         * real quota.
         */
        const val HEAP_MB = 128

        /** Unplanned restarts (a crash, a timeout, the memory cap) allowed in [RESTART_WINDOW_MS]. */
        const val MAX_RESTARTS = 3
        const val RESTART_WINDOW_MS = 10 * 60_000L
    }
}

/**
 * How many unplanned restarts the host may take in a window. [allow] records
 * one and says yes, or says no once the window holds [max]; a restart that
 * is refused leaves the extensions off until the user asks again.
 */
class RestartBudget(
    private val windowMs: Long,
    private val max: Int,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    private val restarts = ArrayDeque<Long>()

    @Synchronized
    fun allow(): Boolean {
        val now = clock()
        while (restarts.isNotEmpty() && now - restarts.first() >= windowMs) restarts.removeFirst()
        if (restarts.size >= max) return false
        restarts.addLast(now)
        return true
    }

    /** Restarts in the window now. */
    @Synchronized
    fun count(): Int {
        val now = clock()
        while (restarts.isNotEmpty() && now - restarts.first() >= windowMs) restarts.removeFirst()
        return restarts.size
    }
}
