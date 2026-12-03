package dev.codeforge.app.extensions

/**
 * The limits the extension host runs under (Phase 8 W5; ADR-0017,
 * docs/EXTENSION_API.md §7). The first values are proposals: PHASE_8_PLAN
 * line 71–72 measured about 50 MiB of PSS at rest, 16 MiB of data costing
 * 16 MiB, and a V8 heap cap that binds at a different number than its flag.
 * The arm64 phone measures them before they are final (PHASE_8_PLAN W5 → G6).
 */
data class ExtensionHostLimits(
    /** Ends the host when its whole tree's PSS passes this, in KiB. */
    val memoryCapKib: Long = MEMORY_CAP_KIB,
    /** How often the tree's memory is read. */
    val sampleEveryMs: Long = SAMPLE_EVERY_MS,
    /** A load, an activation and a command each get this long; past it the host is ended. */
    val loadMs: Long = LOAD_MS,
    val activateMs: Long = ACTIVATE_MS,
    val commandMs: Long = COMMAND_MS,
) {
    companion object {
        /** Whole-tree PSS cap: the host, its extensions' data and what V8 holds outside its heap. */
        const val MEMORY_CAP_KIB = 256L * 1024

        const val SAMPLE_EVERY_MS = 2_000L
        const val LOAD_MS = 5_000L
        const val ACTIVATE_MS = 10_000L
        const val COMMAND_MS = 10_000L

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
