package dev.codeforge.app.extensions

import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.CRC32
import java.util.zip.Deflater

/**
 * Builds zip files byte by byte, including ones no honest tool would write.
 *
 * `ZipOutputStream` cannot make the packages this phase has to refuse: it
 * will not set a unix mode (so no symlink and no executable bit), it will
 * not write the same name twice, and it will not let a central directory
 * disagree with the body. Those are precisely the archives an installer must
 * survive, so the corpus is written here, by hand, in the format's own
 * terms.
 *
 * Only what the tests need is implemented: no Zip64, no data descriptors, no
 * comments, one disk.
 */
class ZipForge {
    /** One member of the archive. */
    data class Member(
        val name: String,
        val bytes: ByteArray,
        /** The unix mode in the central directory's external attributes. */
        val mode: Int = REGULAR,
        /** Whether the body is deflated; false stores it. */
        val deflated: Boolean = false,
        /** The size the directory claims, when it should lie. */
        val declaredSize: Long? = null,
        /** Whether it appears in the central directory at all. */
        val listed: Boolean = true,
        /** Whether its body appears between the local headers. */
        val carried: Boolean = true,
        /** Whether the name is written as UTF-8 (the flag, not the bytes). */
        val utf8: Boolean = true,
        /** The compression method the directory claims, when it should lie. */
        val declaredMethod: Int? = null,
        /** Whether the entry claims to be encrypted. */
        val encrypted: Boolean = false,
    )

    private val members = ArrayList<Member>()

    fun add(
        name: String,
        text: String,
        mode: Int = REGULAR,
        deflated: Boolean = false,
        declaredSize: Long? = null,
        listed: Boolean = true,
        carried: Boolean = true,
        utf8: Boolean = true,
        declaredMethod: Int? = null,
        encrypted: Boolean = false,
    ): ZipForge = add(
        Member(
            name = name,
            bytes = text.toByteArray(Charsets.UTF_8),
            mode = mode,
            deflated = deflated,
            declaredSize = declaredSize,
            listed = listed,
            carried = carried,
            utf8 = utf8,
            declaredMethod = declaredMethod,
            encrypted = encrypted,
        ),
    )

    fun add(member: Member): ZipForge {
        members += member
        return this
    }

    /** A directory entry, whose name ends in `/`. */
    fun addDirectory(name: String): ZipForge =
        add(Member(name = name.trimEnd('/') + "/", bytes = ByteArray(0), mode = DIRECTORY))

    /** Writes the archive to [file] and returns it. */
    fun writeTo(file: File): File {
        file.parentFile?.mkdirs()
        file.writeBytes(bytes())
        return file
    }

    fun bytes(): ByteArray {
        val body = ByteArrayOutputStream()
        val central = ByteArrayOutputStream()
        var listed = 0
        for (member in members) {
            val name = member.name.toByteArray(Charsets.UTF_8)
            val stored = if (member.deflated) deflate(member.bytes) else member.bytes
            val crc = CRC32().apply { update(member.bytes) }.value
            val size = member.declaredSize ?: member.bytes.size.toLong()
            val method = member.declaredMethod ?: if (member.deflated) DEFLATED else STORED
            val offset = body.size().toLong()
            if (member.carried) {
                body.write(
                    local(
                        name = name,
                        method = method,
                        crc = crc,
                        compressed = stored.size.toLong(),
                        size = member.bytes.size.toLong(),
                        flags = flags(member),
                    ),
                )
                body.write(stored)
            }
            if (!member.listed) continue
            listed++
            central.write(
                directory(
                    name = name,
                    method = method,
                    crc = crc,
                    compressed = stored.size.toLong(),
                    size = size,
                    mode = member.mode,
                    offset = offset,
                    flags = flags(member),
                ),
            )
        }
        val out = ByteArrayOutputStream()
        out.write(body.toByteArray())
        val centralOffset = out.size().toLong()
        out.write(central.toByteArray())
        out.write(end(listed, central.size().toLong(), centralOffset))
        return out.toByteArray()
    }

    private fun flags(member: Member): Int =
        (if (member.utf8) FLAG_UTF8 else 0) or (if (member.encrypted) FLAG_ENCRYPTED else 0)

    private fun local(
        name: ByteArray,
        method: Int,
        crc: Long,
        compressed: Long,
        size: Long,
        flags: Int,
    ): ByteArray {
        val header = ByteArrayOutputStream()
        header.write(u32(0x04034b50L))
        header.write(u16(20))
        header.write(u16(flags))
        header.write(u16(method))
        header.write(u16(0))
        header.write(u16(DOS_DATE))
        header.write(u32(crc))
        header.write(u32(compressed))
        header.write(u32(size))
        header.write(u16(name.size))
        header.write(u16(0))
        header.write(name)
        return header.toByteArray()
    }

    private fun directory(
        name: ByteArray,
        method: Int,
        crc: Long,
        compressed: Long,
        size: Long,
        mode: Int,
        offset: Long,
        flags: Int,
    ): ByteArray {
        val record = ByteArrayOutputStream()
        record.write(u32(0x02014b50L))
        record.write(u16((UNIX shl 8) or 20))
        record.write(u16(20))
        record.write(u16(flags))
        record.write(u16(method))
        record.write(u16(0))
        record.write(u16(DOS_DATE))
        record.write(u32(crc))
        record.write(u32(compressed))
        record.write(u32(size))
        record.write(u16(name.size))
        record.write(u16(0))
        record.write(u16(0))
        record.write(u16(0))
        record.write(u16(0))
        record.write(u32((mode.toLong() and 0xFFFF) shl 16))
        record.write(u32(offset))
        record.write(name)
        return record.toByteArray()
    }

    private fun end(entries: Int, size: Long, offset: Long): ByteArray {
        val record = ByteArrayOutputStream()
        record.write(u32(0x06054b50L))
        record.write(u16(0))
        record.write(u16(0))
        record.write(u16(entries))
        record.write(u16(entries))
        record.write(u32(size))
        record.write(u32(offset))
        record.write(u16(0))
        return record.toByteArray()
    }

    private fun deflate(data: ByteArray): ByteArray {
        val deflater = Deflater(Deflater.BEST_COMPRESSION, true)
        deflater.setInput(data)
        deflater.finish()
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        while (!deflater.finished()) {
            val written = deflater.deflate(buffer)
            out.write(buffer, 0, written)
        }
        deflater.end()
        return out.toByteArray()
    }

    private fun u16(value: Int): ByteArray =
        byteArrayOf((value and 0xFF).toByte(), ((value shr 8) and 0xFF).toByte())

    private fun u32(value: Long): ByteArray = byteArrayOf(
        (value and 0xFF).toByte(),
        ((value shr 8) and 0xFF).toByte(),
        ((value shr 16) and 0xFF).toByte(),
        ((value shr 24) and 0xFF).toByte(),
    )

    companion object {
        /** `-rw-r--r--`: what every file in an honest package is. */
        const val REGULAR = 0x81A4

        /** `drwxr-xr-x`. */
        const val DIRECTORY = 0x41ED

        /** `-rwxr-xr-x`: refused. */
        const val EXECUTABLE = 0x81ED

        /** `lrwxrwxrwx`: refused. */
        const val SYMLINK = 0xA1FF

        const val STORED = 0
        const val DEFLATED = 8

        /** A method nothing reads: bzip2. */
        const val BZIP2 = 12

        private const val UNIX = 3
        private const val FLAG_UTF8 = 0x800
        private const val FLAG_ENCRYPTED = 0x1
        private const val DOS_DATE = 0x5721
    }
}
