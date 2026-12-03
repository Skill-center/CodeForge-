package dev.codeforge.app.extensions

import dev.codeforge.app.runtime.EndReason
import dev.codeforge.app.runtime.LauncherStatus
import dev.codeforge.app.runtime.RuntimeEnvironment
import dev.codeforge.app.runtime.SessionKind
import dev.codeforge.app.runtime.SessionLimits
import dev.codeforge.app.runtime.SessionRegistry
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/**
 * Starts the extension host (Phase 8 W5, ADR-0017) the way the language
 * servers start (LspHost): the runtime's node runs the host's bundle, under
 * the launcher (libcodeforge-spawn.so), in a session and process group of its
 * own, under the sessions' limits, and ended with its whole tree. Its
 * working folder is the runtime's home, never a project's, and its
 * environment is the runtime's own, with V8's heap capped at [heapMb] as a
 * backstop (ExtensionHostLimits.HEAP_MB).
 */
class ExtensionHostLaunch(
    private val environment: RuntimeEnvironment,
    private val launcher: File,
    private val sessions: SessionRegistry,
    /** The host's bundle (extension-host/build/extension_host.cjs), in the app's files. */
    private val bundle: File,
    /** Where the launcher's status files go: the runtime's state folder. */
    private val stateDirectory: File,
    private val limits: SessionLimits = SessionLimits.SESSION,
    private val heapMb: Int = ExtensionHostLimits.HEAP_MB,
) {
    /** Starts one host process. Never throws: a failure says why. */
    fun start(): HostLaunch {
        val node = File(environment.bin, NODE)
        if (!node.exists()) return HostLaunch.Failed("the runtime has no $NODE")
        if (!launcher.isFile) return HostLaunch.Failed("the launcher is missing: $launcher")
        if (!bundle.isFile) return HostLaunch.Failed("the extension host is missing from this build: $bundle")
        var statusFile: File? = null
        val process = try {
            environment.prepare()
            if (!stateDirectory.isDirectory && !stateDirectory.mkdirs() && !stateDirectory.isDirectory) {
                throw IOException("could not create $stateDirectory")
            }
            val status = File.createTempFile("ext-host-", ".status", stateDirectory)
            statusFile = status
            val command = listOf(
                launcher.absolutePath,
                "--status", status.absolutePath,
                "--grace", sessions.graceMs.toString(),
            ) + limits.arguments() + listOf("--", node.absolutePath, bundle.absolutePath)
            val builder = ProcessBuilder(command).directory(environment.home)
            builder.environment().clear()
            builder.environment().putAll(environment.variables(environment.home))
            builder.environment()[NODE_OPTIONS] = "--max-old-space-size=$heapMb"
            builder.start()
        } catch (failure: IOException) {
            statusFile?.delete()
            return HostLaunch.Failed("could not start the launcher: ${failure.message}")
        }
        val registered = sessions.register(process, statusFile!!, "extension host", 0L, SessionKind.EXTENSION_HOST)
        return HostLaunch.Started(Transport(process, registered, sessions))
    }

    /** The host's process, as its launcher session holds it. */
    private class Transport(
        private val process: Process,
        private val registered: SessionRegistry.Session,
        private val sessions: SessionRegistry,
    ) : HostTransport {
        override val stdin: OutputStream get() = process.outputStream
        override val stdout: InputStream get() = process.inputStream
        override val stderr: InputStream get() = process.errorStream

        override fun group(): Int? = registered.group()

        override fun await(): HostExit {
            try {
                process.waitFor()
            } catch (interrupted: InterruptedException) {
                Thread.currentThread().interrupt()
            }
            val status = LauncherStatus.read(registered.statusFile)
            return HostExit(status?.reason ?: "lost", status?.exit, status?.signal)
        }

        override fun end() {
            sessions.end(registered, EndReason.ENDED)
        }

        override fun release() {
            sessions.finished(registered)
            registered.statusFile.delete()
        }
    }

    companion object {
        /** The runtime's node, which runs the host. */
        const val NODE = "node"
        const val NODE_OPTIONS = "NODE_OPTIONS"
    }
}
