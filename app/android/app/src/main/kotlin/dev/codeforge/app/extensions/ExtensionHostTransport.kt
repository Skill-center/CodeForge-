package dev.codeforge.app.extensions

import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.LinkedBlockingQueue

/** How the host's process ended, as its launcher reported it: [reason] is exited, signaled, stopped, lost, ... */
data class HostExit(val reason: String, val exitCode: Int?, val signal: Int?)

/**
 * The host's process, as the supervisor sees it: its pipes, its memory and
 * how it ends. The real one is a launcher session (ExtensionHostLaunch); the
 * tests use their own.
 */
interface HostTransport {
    /** What the app writes: one message per line. */
    val stdin: OutputStream

    /** What the host writes: one message per line. */
    val stdout: InputStream

    /** What the host logs; kept as a tail, never parsed. */
    val stderr: InputStream

    /** The process group, which is the whole tree's memory; null while unknown. */
    fun group(): Int?

    /** Blocks until the process has ended. */
    fun await(): HostExit

    /** Ends the process with its whole tree. */
    fun end()

    /** Frees what the process held once it has ended. */
    fun release()
}

/** One line from the host: its text, or a line past the cap, which is skipped. */
sealed interface HostLine {
    data class Text(val text: String) : HostLine

    data object Overlong : HostLine
}

/**
 * Reads the host's lines. A line longer than [maxChars] characters is
 * [HostLine.Overlong] and its bytes are dropped as they come, so a host
 * cannot make the app buffer more than the cap.
 */
class HostLineReader(input: InputStream, private val maxChars: Int) {
    private val input = BufferedInputStream(input)

    /** The next line, or null at the end of the stream. */
    fun next(): HostLine? {
        // UTF-8 takes at most three bytes for a UTF-16 unit, so this cap never refuses a line the characters allow.
        val maxBytes = maxChars.toLong() * 3
        val line = ByteArrayOutputStream()
        var overlong = false
        while (true) {
            val byte = input.read()
            if (byte < 0) {
                return when {
                    overlong -> HostLine.Overlong
                    line.size() == 0 -> null
                    else -> HostLine.Text(String(line.toByteArray(), Charsets.UTF_8))
                }
            }
            if (byte == '\n'.code) {
                return if (overlong) HostLine.Overlong else HostLine.Text(String(line.toByteArray(), Charsets.UTF_8))
            }
            if (!overlong) {
                if (line.size() >= maxBytes) {
                    overlong = true
                    line.reset()
                } else {
                    line.write(byte)
                }
            }
        }
    }
}

/**
 * One host process's pipes: a reader thread that hands each line on, a
 * writer thread that takes what the app queues (so a slow host never blocks
 * the app's thread), and a stderr tail.
 */
internal class HostConnection(
    private val transport: HostTransport,
    private val onLine: (HostLine) -> Unit,
) {
    private object Stop

    private val outbox = LinkedBlockingQueue<Any>()

    @Volatile
    private var writing = true

    private val stderr = StringBuilder()

    fun start() {
        daemon("codeforge-ext-host-out") {
            val reader = HostLineReader(transport.stdout, HostProtocol.MAX_LINE_CHARS)
            try {
                while (true) {
                    val line = reader.next() ?: break
                    onLine(line)
                }
            } catch (closed: IOException) {
                // The host ended: its exit says how.
            }
        }
        daemon("codeforge-ext-host-in") {
            try {
                val output = transport.stdin
                while (true) {
                    val next = outbox.take()
                    if (next === Stop) break
                    output.write((next as String).toByteArray(Charsets.UTF_8))
                    output.flush()
                }
            } catch (closed: IOException) {
                // The host has gone: its exit says how.
            } catch (interrupted: InterruptedException) {
                Thread.currentThread().interrupt()
            } finally {
                writing = false
                try {
                    transport.stdin.close()
                } catch (ignored: IOException) {
                    // Closed already.
                }
            }
        }
        daemon("codeforge-ext-host-err") {
            val buffer = ByteArray(ERROR_CHUNK)
            try {
                while (true) {
                    val count = transport.stderr.read(buffer)
                    if (count < 0) break
                    val text = String(buffer, 0, count, Charsets.UTF_8)
                    synchronized(stderr) {
                        stderr.append(text)
                        if (stderr.length > 2 * STDERR_KEPT) stderr.delete(0, stderr.length - STDERR_KEPT)
                    }
                }
            } catch (closed: IOException) {
                // The host has ended.
            }
        }
    }

    /** Queues [line] for the host's stdin; false once the host can take no more. */
    fun send(line: String): Boolean {
        if (!writing) return false
        outbox.offer(line)
        return true
    }

    /** What the host last wrote to stderr. */
    fun stderrTail(): String = synchronized(stderr) { stderr.toString().takeLast(STDERR_KEPT) }

    private fun daemon(name: String, body: () -> Unit) {
        Thread({ body() }, name).apply {
            isDaemon = true
            start()
        }
    }

    private companion object {
        const val ERROR_CHUNK = 1024
        const val STDERR_KEPT = 4096
    }
}
