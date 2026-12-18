package dev.codeforge.app.extensions

import java.io.File
import java.io.IOException
import java.io.InputStream

/**
 * Finds the extension host's bundle (Phase 8 W5, ADR-0017) for the launcher,
 * which runs it as a file. The bundle is built from extension-host/ by the
 * extension-host CI job and carried in the APK's assets at [ASSET]; node
 * cannot read an asset, so it is copied out into [directory] (the app's
 * files folder) on every resolve. The copy is always rewritten, so an
 * updated app never runs an older host, and the write is atomic.
 *
 * [open] answers null when the APK has no bundle (a build without the host
 * job's output); [resolve] then says so with null, and the launch reports
 * that the host is missing from this build.
 */
class ExtensionHostBundle(
    private val open: (String) -> InputStream?,
    private val directory: File,
) {
    /** The extracted bundle's file, or null when this build carries none. */
    fun resolve(): File? {
        val target = File(directory, FILE_NAME)
        val partial = File(directory, "$FILE_NAME.partial")
        return try {
            val input = open(ASSET) ?: return null
            input.use { source ->
                if (!directory.isDirectory && !directory.mkdirs() && !directory.isDirectory) {
                    throw IOException("could not create $directory")
                }
                partial.outputStream().use { source.copyTo(it) }
            }
            if (!partial.renameTo(target)) {
                // renameTo cannot replace on every platform: replace by hand.
                target.delete()
                if (!partial.renameTo(target)) throw IOException("could not place $target")
            }
            target
        } catch (failure: IOException) {
            partial.delete()
            null
        }
    }

    companion object {
        /** The bundle's path in the APK's assets. */
        const val ASSET = "extension-host/extension_host.cjs"

        /** The file name it is extracted to. */
        const val FILE_NAME = "extension_host.cjs"
    }
}
