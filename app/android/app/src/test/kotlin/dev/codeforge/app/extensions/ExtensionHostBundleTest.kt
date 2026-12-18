package dev.codeforge.app.extensions

import java.io.ByteArrayInputStream
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ExtensionHostBundleTest {
    private fun folder(): File = Files.createTempDirectory("ext-host-bundle").toFile()

    @Test
    fun extractsTheAssetIntoTheFolderAndRewritesItOnEveryResolve() {
        val dir = folder()
        val target = File(dir, "files")
        var content = "one".toByteArray()
        val bundle = ExtensionHostBundle(
            open = { name -> if (name == ExtensionHostBundle.ASSET) ByteArrayInputStream(content) else null },
            directory = target,
        )

        val first = bundle.resolve()!!
        assertEquals(File(target, ExtensionHostBundle.FILE_NAME), first)
        assertArrayEquals(content, first.readBytes())

        content = "two, newer".toByteArray()
        val second = bundle.resolve()!!
        assertArrayEquals(content, second.readBytes())
        assertFalse(File(target, "${ExtensionHostBundle.FILE_NAME}.partial").exists())
        dir.deleteRecursively()
    }

    @Test
    fun answersNullWhenTheBuildCarriesNoBundle() {
        val dir = folder()
        val bundle = ExtensionHostBundle(open = { null }, directory = File(dir, "files"))

        assertNull(bundle.resolve())
        assertFalse(File(dir, "files").exists())
        dir.deleteRecursively()
    }

    @Test
    fun answersNullWhenTheFolderCannotBeWritten() {
        val dir = folder()
        val blocker = File(dir, "blocked").apply { writeText("a file, not a folder") }
        val bundle = ExtensionHostBundle(
            open = { ByteArrayInputStream("x".toByteArray()) },
            directory = blocker,
        )

        assertNull(bundle.resolve())
        assertTrue(blocker.isFile)
        dir.deleteRecursively()
    }
}
