package dev.codeforge.app.extensions

import dev.codeforge.app.runtime.SealedRuntime
import java.io.File
import java.io.IOException

/**
 * Where an extension lives on the device, and how it gets there and leaves
 * (Phase 8 W2; docs/EXTENSION_API.md §2, §8).
 *
 * The one property this class exists to hold is **all or nothing**: after any
 * call, an extension is either whole at its place with a marker, or not there
 * at all. There is no state in between for the rest of the app to trip over,
 * and a failed install never damages the copy that was already working.
 *
 * It is bought the way the runtime and the language servers buy it: write
 * into a staging folder beside the destination, and make the last step a
 * rename, which the filesystem does atomically.
 *
 *     extensions/
 *       com.example.theme/              the install
 *         .codeforge-extension.properties   written last, inside staging
 *         extension.json
 *         themes/midnight.json
 *       .staging-com.example.theme-171…     while installing; removed always
 *       .old-com.example.theme-171…         the previous copy, while replacing
 *
 * An upgrade moves the old copy to `.old-…` first, renames staging into
 * place, and only then deletes the old one. If the process dies between the
 * two renames, [sweep] finds the leftovers on the next start: a `.staging-`
 * folder is simply removed, and so is an `.old-` one — the install it belongs
 * to either made it into place or never existed.
 *
 * Nothing here runs an extension, grants it anything, or decides whether the
 * user wants it. Installing is not enabling (W4), and a package that asks for
 * permissions is installed with none of them granted.
 *
 * What it does do, between unpacking and the marker, is read every Tier 0
 * file the manifest names ([Tier0.check], W3). An extension that is on the
 * disk is therefore one whose themes, snippets, keymaps, icons and languages
 * this build has already parsed — the user never turns one on and watches it
 * fail.
 */
class ExtensionInstaller(
    /** The runtime's root (RuntimeEnvironment.root), whose codeforge/ folder holds our state. */
    root: File,
    /** This build's version, which a package's `engines.codeforge` must accept. */
    private val codeforgeVersion: String,
    private val clock: () -> Long = System::nanoTime,
    private val now: () -> Long = System::currentTimeMillis,
    private val freeSpace: (File) -> Long = { it.usableSpace },
) {
    /** An extension at its place. */
    data class Installed(
        val manifest: ExtensionManifest,
        val directory: File,
        /** The `.cfext` file's SHA-256, from the marker. */
        val identity: String,
        val files: Int,
        val bytes: Long,
        /** When it was installed, in milliseconds since the epoch. */
        val installedAt: Long,
    ) {
        val id: String get() = manifest.id

        /** The file the host runs, or null for a Tier 0 extension. */
        val main: File? get() = manifest.main?.let { File(directory, it) }
    }

    /** What an install did. [replaced] is the version that was there before, if any. */
    data class Outcome(
        val installed: Installed,
        val replaced: String?,
        val millis: Long,
    )

    /** One folder per extension, each with its marker. */
    val directory: File = File(root, "codeforge/extensions")

    /**
     * Installs [file], replacing any copy of the same extension. Throws
     * [ExtensionFailure] and leaves the folder as it found it.
     */
    @Synchronized
    fun install(file: File): Outcome {
        val started = clock()
        val inspection = ExtensionPackage.inspect(file, codeforgeVersion)
        val manifest = inspection.manifest
        val place = File(directory, manifest.id)
        val staging = File(directory, STAGING_PREFIX + manifest.id + "-" + now())
        val previous = read(place)
        try {
            prepare(staging, inspection.bytes)
            val files = ExtensionPackage.extract(file, inspection, staging)
            // Every Tier 0 file is read here, while the extension is still
            // in staging and "no" costs nothing: a theme that fails 4.5:1, a
            // keymap on a key the system owns or a snippet for a language
            // nobody has refuses the install instead of surfacing the day
            // the user switches it on (Phase 8 W3).
            Tier0.check(staging, manifest)
            val millis = millisSince(started)
            try {
                SealedRuntime.write(
                    File(staging, MARKER),
                    marker(inspection, files, millis).toByteArray(Charsets.UTF_8),
                )
                replace(place, staging)
            } catch (failure: IOException) {
                throw ExtensionFailure(
                    ExtensionProblem.STORAGE,
                    failure.message ?: "the extension could not be put in place",
                    failure,
                )
            }
            return Outcome(
                installed = Installed(
                    manifest = manifest,
                    directory = place,
                    identity = inspection.identity,
                    files = files,
                    bytes = inspection.bytes,
                    installedAt = now(),
                ),
                replaced = previous?.manifest?.version,
                millis = millis,
            )
        } finally {
            staging.deleteRecursively()
        }
    }

    /** Every extension at its place, by id. A folder we cannot read is not one. */
    @Synchronized
    fun installed(): List<Installed> {
        val folders = directory.listFiles().orEmpty()
            .filter { it.isDirectory && !it.name.startsWith(".") }
            .sortedBy { it.name }
        return folders.mapNotNull { read(it) }
    }

    /** The extension [id], or null when it is not installed. */
    @Synchronized
    fun installed(id: String): Installed? = read(File(directory, id))

    /**
     * Removes [id]: its folder is renamed aside and then deleted, so it
     * disappears at once even if the delete is interrupted. Throws
     * [ExtensionFailure] when it is not installed, or when the rename fails.
     */
    @Synchronized
    fun remove(id: String) {
        val place = File(directory, id)
        if (!place.isDirectory) {
            throw ExtensionFailure(ExtensionProblem.NOT_INSTALLED, "$id is not installed")
        }
        val aside = File(directory, TRASH_PREFIX + id + "-" + now())
        if (!place.renameTo(aside)) {
            throw ExtensionFailure(ExtensionProblem.STORAGE, "$id could not be removed")
        }
        aside.deleteRecursively()
    }

    /**
     * Removes what an interrupted install left behind. Returns how many
     * folders went. Call it once on start, before [installed].
     */
    @Synchronized
    fun sweep(): Int {
        val leftovers = directory.listFiles().orEmpty().filter {
            it.isDirectory && (it.name.startsWith(STAGING_PREFIX) || it.name.startsWith(TRASH_PREFIX))
        }
        var swept = 0
        for (folder in leftovers) {
            if (folder.deleteRecursively()) swept++
        }
        return swept
    }

    private fun prepare(staging: File, bytes: Long) {
        try {
            SealedRuntime.ensureDirectory(directory)
            staging.deleteRecursively()
            SealedRuntime.ensureDirectory(staging)
        } catch (failure: IOException) {
            throw ExtensionFailure(
                ExtensionProblem.STORAGE,
                failure.message ?: "the extensions folder is not writable",
                failure,
            )
        }
        val needed = bytes + bytes / 10 + 64 * 1024
        val free = freeSpace(directory)
        if (free in 0 until needed) {
            throw ExtensionFailure(
                ExtensionProblem.STORAGE,
                "this extension needs ${ExtensionPackage.megabytes(needed)} MB and " +
                    "${ExtensionPackage.megabytes(free)} MB are free",
            )
        }
    }

    /** Puts [staging] at [place]: the old copy is first moved aside, then removed. */
    private fun replace(place: File, staging: File) {
        var aside: File? = null
        if (place.exists()) {
            aside = File(directory, TRASH_PREFIX + place.name + "-" + now())
            if (!place.renameTo(aside)) throw IOException("the installed ${place.name} could not be moved aside")
        }
        if (!staging.renameTo(place)) {
            aside?.renameTo(place)
            throw IOException("${place.name} could not be renamed into place")
        }
        aside?.deleteRecursively()
    }

    /** What is at [place], or null: no marker, an unreadable manifest, or a folder from another build. */
    private fun read(place: File): Installed? {
        if (!place.isDirectory) return null
        val stamp = readMarker(File(place, MARKER)) ?: return null
        val text = try {
            File(place, ExtensionManifest.MANIFEST).takeIf { it.isFile }?.readText(Charsets.UTF_8)
        } catch (unreadable: IOException) {
            null
        } ?: return null
        val manifest = try {
            ExtensionManifest.parse(text, codeforgeVersion)
        } catch (refused: ExtensionFailure) {
            return null
        }
        if (manifest.id != place.name || manifest.version != stamp["version"]) return null
        return Installed(
            manifest = manifest,
            directory = place,
            identity = stamp["identity"].orEmpty(),
            files = stamp["files"]?.toIntOrNull() ?: 0,
            bytes = stamp["bytes"]?.toLongOrNull() ?: 0L,
            installedAt = stamp["installedAt"]?.toLongOrNull() ?: 0L,
        )
    }

    /** The marker's `key=value` lines, or null when there is no marker. */
    private fun readMarker(file: File): Map<String, String>? =
        try {
            if (!file.isFile) {
                null
            } else {
                file.readLines(Charsets.UTF_8).filter { it.contains('=') }
                    .associate { it.substringBefore('=') to it.substringAfter('=') }
            }
        } catch (unreadable: IOException) {
            null
        }

    private fun marker(inspection: ExtensionPackage.Inspection, files: Int, millis: Long): String =
        "identity=${inspection.identity}\nid=${inspection.manifest.id}\n" +
            "version=${inspection.manifest.version}\napi=${inspection.manifest.api}\n" +
            "tier=${inspection.manifest.tier}\nfiles=$files\nbytes=${inspection.bytes}\n" +
            "installedAt=${now()}\ninstallMs=$millis\n"

    private fun millisSince(started: Long): Long = (clock() - started) / 1_000_000L

    companion object {
        /** Written last, inside staging, so its presence means the install finished. */
        const val MARKER = ".codeforge-extension.properties"

        /** The extension of a package file. */
        const val SUFFIX = ".cfext"

        private const val STAGING_PREFIX = ".staging-"
        private const val TRASH_PREFIX = ".old-"
    }
}
