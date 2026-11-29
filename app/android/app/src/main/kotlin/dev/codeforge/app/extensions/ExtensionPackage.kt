package dev.codeforge.app.extensions

import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.io.InputStream
import java.io.RandomAccessFile
import java.security.MessageDigest
import java.util.zip.ZipException
import java.util.zip.ZipInputStream

/**
 * The `.cfext` package: a plain zip, read with suspicion (Phase 8 W2;
 * docs/EXTENSION_API.md §2).
 *
 * A package arrives from a file picker — from the web, from a chat app, from
 * anywhere. It is not signed, it is not reviewed, and it gets as far as the
 * device's storage before anybody looks at it. So the reader's job is to
 * decide, *before a single byte is written*, whether this archive is one we
 * are willing to unpack, and to say why when it is not.
 *
 * The decision is made from the zip's **central directory**, which is read
 * here by hand. `java.util.zip` does not expose an entry's unix mode, and the
 * unix mode is where a symlink and an executable bit live — the two things a
 * sandbox most wants to refuse. Reading the directory ourselves also means
 * every cap is checked against a declared size before anything is inflated.
 *
 * Because a zip can disagree with itself (a central directory that lists one
 * set of entries and local headers that carry another), extraction streams
 * the local headers and refuses any name the directory did not list, then
 * requires at the end that every listed name was seen exactly once. The
 * declared sizes are not trusted either: the write stops at the cap, so a
 * lying directory buys nothing.
 *
 * What is refused, and the code it carries:
 *
 * | refusal | problem |
 * |---|---|
 * | not a zip, truncated, Zip64, encrypted, a method other than store/deflate | [ExtensionProblem.UNREADABLE] |
 * | an absolute name, `..`, a backslash, an empty or `.` segment, a control character, a name twice (even in another case) | [ExtensionProblem.UNSAFE] |
 * | a symlink, or any executable bit | [ExtensionProblem.UNSAFE] |
 * | more than [MAX_ENTRIES] entries, a file past [MAX_FILE_BYTES], everything past [MAX_TOTAL_BYTES], a package file past [MAX_PACKAGE_BYTES], a path past [MAX_PATH] or [MAX_DEPTH] deep | [ExtensionProblem.TOO_LARGE] |
 * | a compression ratio past [MAX_RATIO] on a large entry | [ExtensionProblem.TOO_LARGE] |
 * | no `extension.json`, or one that [ExtensionManifest] refuses | [ExtensionProblem.MALFORMED] |
 * | another `api`, or an `engines.codeforge` this build does not satisfy | [ExtensionProblem.INCOMPATIBLE] |
 * | a path the manifest names and the package does not carry | [ExtensionProblem.MALFORMED] |
 */
object ExtensionPackage {

    /** The most entries a package may hold. A big theme pack is a few dozen. */
    const val MAX_ENTRIES = 2_000

    /** The most one file may hold, unpacked. */
    const val MAX_FILE_BYTES = 8L * 1024 * 1024

    /** The most a package may hold, unpacked, everything together. */
    const val MAX_TOTAL_BYTES = 32L * 1024 * 1024

    /** The most the `.cfext` file itself may be. */
    const val MAX_PACKAGE_BYTES = 16L * 1024 * 1024

    /** The most `extension.json` may be. */
    const val MAX_MANIFEST_BYTES = 64 * 1024

    /** The longest path inside a package. */
    const val MAX_PATH = 180

    /** The deepest a path may nest. */
    const val MAX_DEPTH = 12

    /**
     * The most an entry may expand by. Checked only past [RATIO_FLOOR], so an
     * ordinary small JSON file — which compresses wonderfully — is never
     * suspected. The real defence against a bomb is [MAX_FILE_BYTES] and
     * [MAX_TOTAL_BYTES], enforced while writing; this is the cheap refusal
     * that happens first, before anything is inflated at all.
     */
    const val MAX_RATIO = 500L

    /** Below this unpacked size a ratio means nothing. */
    const val RATIO_FLOOR = 1024L * 1024

    /** One file in the package, as its central directory describes it. */
    data class Entry(
        val name: String,
        val size: Long,
        val compressed: Long,
        val directory: Boolean,
    )

    /** A package that has been read and found acceptable. Nothing is written yet. */
    data class Inspection(
        val manifest: ExtensionManifest,
        val entries: List<Entry>,
        /** Everything unpacked, in bytes. */
        val bytes: Long,
        /** The `.cfext` file's own SHA-256, so an install can be recognised again. */
        val identity: String,
    ) {
        val files: Int get() = entries.count { !it.directory }
    }

    /**
     * Reads [file] and decides whether it may be installed. Throws
     * [ExtensionFailure]; writes nothing anywhere.
     */
    fun inspect(file: File, codeforgeVersion: String): Inspection {
        if (!file.isFile) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "${file.name} is not a file")
        }
        val length = file.length()
        if (length > MAX_PACKAGE_BYTES) {
            throw ExtensionFailure(
                ExtensionProblem.TOO_LARGE,
                "${file.name} is ${megabytes(length)} MB, and ${megabytes(MAX_PACKAGE_BYTES)} MB is the most a package may be",
            )
        }
        if (length < 22) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "${file.name} is too short to be a package")
        }
        val entries = directory(file)
        var bytes = 0L
        val seen = HashSet<String>()
        for (entry in entries) {
            if (!seen.add(entry.name.lowercase())) {
                throw ExtensionFailure(ExtensionProblem.UNSAFE, "the package holds ${entry.name} twice")
            }
            if (entry.directory) continue
            bytes += entry.size
            if (bytes > MAX_TOTAL_BYTES) {
                throw ExtensionFailure(
                    ExtensionProblem.TOO_LARGE,
                    "the package unpacks to more than ${megabytes(MAX_TOTAL_BYTES)} MB",
                )
            }
        }
        val manifestEntry = entries.firstOrNull { it.name == ExtensionManifest.MANIFEST }
            ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "the package has no ${ExtensionManifest.MANIFEST}")
        if (manifestEntry.size > MAX_MANIFEST_BYTES) {
            throw ExtensionFailure(
                ExtensionProblem.TOO_LARGE,
                "${ExtensionManifest.MANIFEST} is ${manifestEntry.size} bytes, and $MAX_MANIFEST_BYTES is the most",
            )
        }
        val text = read(file, ExtensionManifest.MANIFEST, MAX_MANIFEST_BYTES.toLong())
            .toString(Charsets.UTF_8)
        val manifest = ExtensionManifest.parse(text, codeforgeVersion)

        val carried = entries.filter { !it.directory }.map { it.name }.toSet()
        for (path in manifest.contributes.paths() + listOfNotNull(manifest.main)) {
            if (path !in carried) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "the manifest names $path, and the package does not carry it")
            }
        }
        return Inspection(manifest, entries, bytes, identity(file))
    }

    /**
     * Writes the files of [file] into [into], which must be empty. Every name
     * is one [inspect] accepted; anything else stops the extraction. Returns
     * the number of files written.
     */
    fun extract(file: File, inspection: Inspection, into: File): Int {
        val expected = inspection.entries.filter { !it.directory }.associateBy { it.name }
        val written = HashSet<String>()
        var total = 0L
        val root = into.canonicalFile
        val buffer = ByteArray(64 * 1024)
        ZipInputStream(BufferedInputStream(FileInputStream(file))).use { zip ->
            while (true) {
                val entry = try {
                    zip.nextEntry ?: break
                } catch (damaged: ZipException) {
                    throw ExtensionFailure(ExtensionProblem.UNREADABLE, "the package is damaged: ${damaged.message}", damaged)
                }
                val name = entry.name
                if (entry.isDirectory) {
                    zip.closeEntry()
                    continue
                }
                val described = expected[name]
                    ?: throw ExtensionFailure(
                        ExtensionProblem.UNSAFE,
                        "the package's files and its directory disagree: $name is not listed",
                    )
                if (!written.add(name)) {
                    throw ExtensionFailure(ExtensionProblem.UNSAFE, "the package holds $name twice")
                }
                val target = File(root, name)
                if (!target.canonicalPath.startsWith(root.path + File.separator)) {
                    throw ExtensionFailure(ExtensionProblem.UNSAFE, "$name would be written outside the extension's folder")
                }
                val parent = target.parentFile
                if (parent != null && !parent.isDirectory && !parent.mkdirs() && !parent.isDirectory) {
                    throw ExtensionFailure(ExtensionProblem.STORAGE, "cannot create ${parent.name}")
                }
                var size = 0L
                try {
                    target.outputStream().use { out ->
                        while (true) {
                            val read = zip.read(buffer)
                            if (read <= 0) break
                            size += read
                            if (size > MAX_FILE_BYTES || size > described.size) {
                                throw ExtensionFailure(
                                    ExtensionProblem.TOO_LARGE,
                                    "$name holds more than its directory says",
                                )
                            }
                            out.write(buffer, 0, read)
                        }
                    }
                } catch (failure: IOException) {
                    throw ExtensionFailure(ExtensionProblem.STORAGE, "$name could not be written: ${failure.message}", failure)
                }
                if (size != described.size) {
                    throw ExtensionFailure(
                        ExtensionProblem.UNREADABLE,
                        "$name is $size bytes, and the package's directory says ${described.size}",
                    )
                }
                total += size
                if (total > MAX_TOTAL_BYTES) {
                    throw ExtensionFailure(ExtensionProblem.TOO_LARGE, "the package unpacks to more than ${megabytes(MAX_TOTAL_BYTES)} MB")
                }
                zip.closeEntry()
            }
        }
        val missing = expected.keys - written
        if (missing.isNotEmpty()) {
            throw ExtensionFailure(
                ExtensionProblem.UNSAFE,
                "the package's directory lists ${missing.size} file(s) its body does not carry: ${missing.sorted().first()}",
            )
        }
        return written.size
    }

    /** The bytes of one entry, for a file that was inspected. */
    fun read(file: File, name: String, limit: Long): ByteArray {
        ZipInputStream(BufferedInputStream(FileInputStream(file))).use { zip ->
            while (true) {
                val entry = try {
                    zip.nextEntry ?: break
                } catch (damaged: ZipException) {
                    throw ExtensionFailure(ExtensionProblem.UNREADABLE, "the package is damaged: ${damaged.message}", damaged)
                }
                if (entry.name != name) {
                    zip.closeEntry()
                    continue
                }
                return readAtMost(zip, limit, name)
            }
        }
        throw ExtensionFailure(ExtensionProblem.UNREADABLE, "the package has no $name")
    }

    private fun readAtMost(input: InputStream, limit: Long, name: String): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        var total = 0L
        while (true) {
            val read = input.read(buffer)
            if (read <= 0) break
            total += read
            if (total > limit) {
                throw ExtensionFailure(ExtensionProblem.TOO_LARGE, "$name is longer than $limit bytes")
            }
            out.write(buffer, 0, read)
        }
        return out.toByteArray()
    }

    /** The `.cfext` file's SHA-256. */
    fun identity(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        FileInputStream(file).use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    fun megabytes(bytes: Long): Long = (bytes + 1024L * 1024 - 1) / (1024L * 1024)

    // ---- the zip's central directory, read by hand -------------------------

    private const val EOCD = 0x06054b50
    private const val EOCD64_LOCATOR = 0x07064b50
    private const val CEN = 0x02014b50
    private const val CEN_FIXED = 46
    private const val UNIX = 3
    private const val MODE_TYPE = 0xF000
    private const val MODE_SYMLINK = 0xA000
    private const val MODE_DIRECTORY = 0x4000
    private const val MODE_EXECUTABLE = 0x49 // 0o111
    private const val FLAG_ENCRYPTED = 0x1
    private const val FLAG_UTF8 = 0x800
    private const val STORED = 0
    private const val DEFLATED = 8
    private const val U16 = 0xFFFF
    private const val U32 = 0xFFFFFFFFL

    private fun directory(file: File): List<Entry> {
        val bytes = try {
            tail(file)
        } catch (failure: IOException) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "${file.name} could not be read: ${failure.message}", failure)
        }
        val eocd = endRecord(bytes)
            ?: throw ExtensionFailure(ExtensionProblem.UNREADABLE, "${file.name} is not a zip, or its end is damaged")
        // The Zip64 locator sits in the twenty bytes before the end record,
        // and only there — searching the whole tail for its signature would
        // refuse a package that merely holds those four bytes in a file.
        if (eocd >= 20 && u32(bytes, eocd - 20).toInt() == EOCD64_LOCATOR) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "${file.name} is a Zip64 archive; a package is never that large")
        }
        val count = u16(bytes, eocd + 10)
        val size = u32(bytes, eocd + 12)
        val offset = u32(bytes, eocd + 16)
        if (count == U16 || size == U32 || offset == U32) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "${file.name} is a Zip64 archive; a package is never that large")
        }
        if (u16(bytes, eocd + 4) != 0 || u16(bytes, eocd + 6) != 0) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "${file.name} is split across disks")
        }
        if (count > MAX_ENTRIES) {
            throw ExtensionFailure(
                ExtensionProblem.TOO_LARGE,
                "the package holds $count entries, and $MAX_ENTRIES is the most",
            )
        }
        if (offset + size > file.length()) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "${file.name}'s directory points outside the file")
        }
        val central = try {
            slice(file, offset, size.toInt())
        } catch (failure: IOException) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "${file.name}'s directory could not be read", failure)
        }
        val entries = ArrayList<Entry>(count)
        var at = 0
        repeat(count) {
            if (at + CEN_FIXED > central.size || u32(central, at).toInt() != CEN) {
                throw ExtensionFailure(ExtensionProblem.UNREADABLE, "${file.name}'s directory is damaged")
            }
            entries += entry(central, at, file.name)
            val nameLength = u16(central, at + 28)
            val extraLength = u16(central, at + 30)
            val commentLength = u16(central, at + 32)
            at += CEN_FIXED + nameLength + extraLength + commentLength
        }
        return entries
    }

    private fun entry(central: ByteArray, at: Int, pkg: String): Entry {
        val host = u16(central, at + 4) shr 8
        val flags = u16(central, at + 8)
        val method = u16(central, at + 10)
        val compressed = u32(central, at + 20)
        val size = u32(central, at + 24)
        val nameLength = u16(central, at + 28)
        val attributes = u32(central, at + 38)
        if (at + CEN_FIXED + nameLength > central.size) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "$pkg's directory is damaged")
        }
        val raw = central.copyOfRange(at + CEN_FIXED, at + CEN_FIXED + nameLength)
        if (flags and FLAG_UTF8 == 0 && raw.any { it.toInt() and 0x80 != 0 }) {
            throw ExtensionFailure(ExtensionProblem.UNSAFE, "$pkg holds a name that is not UTF-8")
        }
        val name = String(raw, Charsets.UTF_8)
        if (flags and FLAG_ENCRYPTED != 0) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "$name is encrypted")
        }
        if (method != STORED && method != DEFLATED) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "$name uses compression method $method, and only store and deflate are read")
        }
        if (size == U32 || compressed == U32) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "$name is a Zip64 entry")
        }
        val mode = if (host == UNIX) (attributes ushr 16).toInt() and U16 else 0
        val directory = name.endsWith("/") || (mode and MODE_TYPE) == MODE_DIRECTORY
        if ((mode and MODE_TYPE) == MODE_SYMLINK) {
            throw ExtensionFailure(ExtensionProblem.UNSAFE, "$name is a symbolic link, and a package may not hold one")
        }
        if (!directory && (mode and MODE_EXECUTABLE) != 0) {
            throw ExtensionFailure(
                ExtensionProblem.UNSAFE,
                "$name is executable, and nothing in a package may be: an extension's code is JavaScript the host runs",
            )
        }
        safeName(if (directory) name.trimEnd('/') else name, pkg)
        if (!directory) {
            if (size > MAX_FILE_BYTES) {
                throw ExtensionFailure(
                    ExtensionProblem.TOO_LARGE,
                    "$name unpacks to ${megabytes(size)} MB, and ${megabytes(MAX_FILE_BYTES)} MB is the most one file may be",
                )
            }
            if (size > RATIO_FLOOR && compressed > 0 && size / compressed > MAX_RATIO) {
                throw ExtensionFailure(
                    ExtensionProblem.TOO_LARGE,
                    "$name expands ${size / compressed} times, and $MAX_RATIO is the most",
                )
            }
        }
        return Entry(name = if (directory) name.trimEnd('/') + "/" else name, size = size, compressed = compressed, directory = directory)
    }

    /** The name rules. A refusal here is why an archive never reaches the disk. */
    private fun safeName(name: String, pkg: String) {
        if (name.isEmpty()) {
            throw ExtensionFailure(ExtensionProblem.UNSAFE, "$pkg holds an entry with no name")
        }
        if (name.length > MAX_PATH) {
            throw ExtensionFailure(ExtensionProblem.TOO_LARGE, "a path is ${name.length} characters, and $MAX_PATH is the most: $name")
        }
        if (name.startsWith("/") || (name.length > 1 && name[1] == ':')) {
            throw ExtensionFailure(ExtensionProblem.UNSAFE, "$name is an absolute path")
        }
        if (name.contains('\\')) {
            throw ExtensionFailure(ExtensionProblem.UNSAFE, "$name holds a backslash")
        }
        if (name.any { it.isISOControl() }) {
            throw ExtensionFailure(ExtensionProblem.UNSAFE, "$pkg holds a name with a control character")
        }
        val segments = name.split('/')
        if (segments.size > MAX_DEPTH) {
            throw ExtensionFailure(ExtensionProblem.TOO_LARGE, "$name nests ${segments.size} deep, and $MAX_DEPTH is the most")
        }
        for (segment in segments) {
            when {
                segment.isEmpty() -> throw ExtensionFailure(ExtensionProblem.UNSAFE, "$name has an empty part")
                segment == "." -> throw ExtensionFailure(ExtensionProblem.UNSAFE, "$name has a . part")
                segment == ".." -> throw ExtensionFailure(ExtensionProblem.UNSAFE, "$name climbs out of the package with ..")
                segment.endsWith(" ") || segment.endsWith(".") ->
                    throw ExtensionFailure(ExtensionProblem.UNSAFE, "$name has a part that ends in a space or a dot")
            }
        }
    }

    /** The last 64 KiB and change, where the end-of-directory record must be. */
    private fun tail(file: File): ByteArray {
        val length = file.length()
        val want = minOf(length, 66L * 1024)
        return slice(file, length - want, want.toInt())
    }

    private fun slice(file: File, offset: Long, size: Int): ByteArray {
        RandomAccessFile(file, "r").use { handle ->
            handle.seek(offset)
            val bytes = ByteArray(size)
            handle.readFully(bytes)
            return bytes
        }
    }

    /**
     * Where the end-of-directory record starts in [bytes], or null. The
     * signature alone is not enough — a stored file can hold those four
     * bytes — so the record's own comment length must account for exactly
     * the rest of the file.
     */
    private fun endRecord(bytes: ByteArray): Int? {
        for (at in bytes.size - 22 downTo 0) {
            if (u32(bytes, at).toInt() != EOCD) continue
            val comment = u16(bytes, at + 20)
            if (at + 22 + comment == bytes.size) return at
        }
        return null
    }

    private fun u16(bytes: ByteArray, at: Int): Int {
        if (at + 2 > bytes.size) throw ExtensionFailure(ExtensionProblem.UNREADABLE, "the package's directory is truncated")
        return (bytes[at].toInt() and 0xFF) or ((bytes[at + 1].toInt() and 0xFF) shl 8)
    }

    private fun u32(bytes: ByteArray, at: Int): Long {
        if (at + 4 > bytes.size) throw ExtensionFailure(ExtensionProblem.UNREADABLE, "the package's directory is truncated")
        return (bytes[at].toLong() and 0xFF) or
            ((bytes[at + 1].toLong() and 0xFF) shl 8) or
            ((bytes[at + 2].toLong() and 0xFF) shl 16) or
            ((bytes[at + 3].toLong() and 0xFF) shl 24)
    }
}
