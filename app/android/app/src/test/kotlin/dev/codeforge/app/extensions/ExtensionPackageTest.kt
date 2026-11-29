package dev.codeforge.app.extensions

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * The `.cfext` reader's corpus (Phase 8 W2, gate G2; docs/EXTENSION_API.md
 * §2): one package that is right, and then the archives an installer has to
 * survive — a path that climbs out, a symlink, an executable bit, a bomb, a
 * directory that disagrees with the body, a manifest from a later API.
 *
 * Every refusal is checked three ways: the [ExtensionProblem], a fragment of
 * the message the user is shown, and that **nothing was written** — the
 * folder we point the reader at stays empty, because a package is judged
 * from its directory before a byte is inflated.
 */
class ExtensionPackageTest {
    @get:Rule
    val temp = TemporaryFolder()

    private val version = "0.1.0"

    private lateinit var into: File

    private fun pkg(name: String = "demo.cfext"): File = File(temp.root, name)

    private fun forge(
        manifest: String = manifestText(),
        theme: String = "{\"name\":\"Midnight\"}",
    ): ZipForge = ZipForge()
        .add("extension.json", manifest)
        .addDirectory("themes")
        .add("themes/midnight.json", theme)

    private fun manifestText(
        id: String = "forge.midnight",
        api: String = "1",
        engines: String = ">=0.1",
        extra: String = "",
        contributes: String = THEME_CONTRIBUTION,
    ): String = """
        {
          "id": "$id",
          "version": "1.2.0",
          "api": "$api",
          "displayName": "Midnight",
          "description": "A dark theme.",
          "publisher": "forge",
          "engines": { "codeforge": "$engines" },$extra
          "contributes": $contributes
        }
    """.trimIndent()

    private fun inspect(file: File): ExtensionPackage.Inspection =
        ExtensionPackage.inspect(file, version)

    /** Inspects [file] and expects a refusal of [problem] whose message holds [says]. */
    private fun refused(file: File, problem: ExtensionProblem, says: String): ExtensionFailure {
        val failure = try {
            inspect(file)
            throw AssertionError("${file.name} was accepted")
        } catch (refusal: ExtensionFailure) {
            refusal
        }
        assertEquals("${file.name}: ${describe(failure)}", problem, failure.problem)
        assertTrue(
            "the message does not say \"$says\": ${failure.message}",
            failure.message.orEmpty().contains(says),
        )
        assertEquals("something was written", emptyList<String>(), into.list().orEmpty().toList())
        return failure
    }

    private fun describe(failure: ExtensionFailure): String = "${failure.problem.code}: ${failure.message}"

    @Before
    fun setUp() {
        into = temp.newFolder("into")
    }

    @Test
    fun readsAPackageThatFollowsTheRules() {
        val file = forge().writeTo(pkg())
        val inspection = inspect(file)
        assertEquals("forge.midnight", inspection.manifest.id)
        assertEquals(0, inspection.manifest.tier)
        assertEquals(2, inspection.files)
        assertEquals(ExtensionPackage.identity(file), inspection.identity)
        assertTrue(inspection.bytes > 0)

        val written = ExtensionPackage.extract(file, inspection, into)
        assertEquals(2, written)
        assertTrue(File(into, "extension.json").isFile)
        assertEquals("{\"name\":\"Midnight\"}", File(into, "themes/midnight.json").readText())
    }

    @Test
    fun refusesAPathThatLeavesTheFolder() {
        refused(
            forge().add("../../../etc/passwd", "x").writeTo(pkg()),
            ExtensionProblem.UNSAFE,
            "climbs out of the package",
        )
        refused(
            forge().add("/etc/passwd", "x").writeTo(pkg("absolute.cfext")),
            ExtensionProblem.UNSAFE,
            "is an absolute path",
        )
        refused(
            forge().add("themes\\midnight.json", "x").writeTo(pkg("backslash.cfext")),
            ExtensionProblem.UNSAFE,
            "holds a backslash",
        )
        refused(
            forge().add("themes//midnight.json", "x").writeTo(pkg("empty.cfext")),
            ExtensionProblem.UNSAFE,
            "has an empty part",
        )
        refused(
            forge().add("themes/./midnight.json", "x").writeTo(pkg("dot.cfext")),
            ExtensionProblem.UNSAFE,
            "has a . part",
        )
    }

    @Test
    fun refusesASymbolicLink() {
        val file = forge()
            .add("link.json", "../../../etc/passwd", mode = ZipForge.SYMLINK)
            .writeTo(pkg())
        refused(file, ExtensionProblem.UNSAFE, "symbolic link")
    }

    @Test
    fun refusesAnExecutableBit() {
        val file = forge()
            .add("install.sh", "#!/bin/sh\nrm -rf ~\n", mode = ZipForge.EXECUTABLE)
            .writeTo(pkg())
        val failure = refused(file, ExtensionProblem.UNSAFE, "is executable")
        assertTrue(failure.message.orEmpty().contains("JavaScript"))
    }

    @Test
    fun refusesTheSameNameTwice() {
        refused(
            forge().add("themes/midnight.json", "{}").writeTo(pkg()),
            ExtensionProblem.UNSAFE,
            "twice",
        )
        refused(
            forge().add("themes/MIDNIGHT.json", "{}").writeTo(pkg("case.cfext")),
            ExtensionProblem.UNSAFE,
            "twice",
        )
    }

    @Test
    fun refusesAnArchiveWithTooManyEntries() {
        val forge = forge()
        repeat(ExtensionPackage.MAX_ENTRIES) { index -> forge.add("themes/t$index.json", "{}") }
        refused(forge.writeTo(pkg()), ExtensionProblem.TOO_LARGE, "is the most")
    }

    @Test
    fun refusesSizesByArithmeticBeforeAnythingIsWritten() {
        // The central directory's own numbers are enough: nothing is
        // inflated, nothing is written, and a bomb never becomes bytes.
        val one = forge()
            .add("big.json", "{}", declaredSize = ExtensionPackage.MAX_FILE_BYTES + 1)
            .writeTo(pkg())
        refused(one, ExtensionProblem.TOO_LARGE, "is the most one file may be")

        // Six six-megabyte files, declared and not carried: the sum passes
        // the ceiling long before any of them is read. Each carries enough
        // real bytes that the ratio rule is not what refuses it.
        val many = forge()
        val filler = "0123456789abcdef".repeat(1024)
        repeat(6) { index ->
            many.add("themes/part$index.json", filler, declaredSize = 6L * 1024 * 1024)
        }
        refused(many.writeTo(pkg("many.cfext")), ExtensionProblem.TOO_LARGE, "unpacks to more than")
    }

    @Test
    fun refusesAnEntryThatExpandsTooMuch() {
        val zeros = ByteArray(2 * 1024 * 1024)
        val file = forge()
            .add(ZipForge.Member(name = "themes/zeros.json", bytes = zeros, deflated = true))
            .writeTo(pkg())
        refused(file, ExtensionProblem.TOO_LARGE, "expands")
    }

    @Test
    fun refusesAPackageFileThatIsTooBig() {
        val file = pkg("huge.cfext")
        file.writeBytes(ByteArray((ExtensionPackage.MAX_PACKAGE_BYTES + 1).toInt()))
        refused(file, ExtensionProblem.TOO_LARGE, "is the most a package may be")
    }

    @Test
    fun refusesWhatIsNotAZip() {
        refused(
            pkg("text.cfext").also { it.writeText("I am not a zip, I am a free man.") },
            ExtensionProblem.UNREADABLE,
            "is not a zip",
        )
        val truncated = forge().bytes()
        refused(
            pkg("cut.cfext").also { it.writeBytes(truncated.copyOf(truncated.size - 40)) },
            ExtensionProblem.UNREADABLE,
            "is not a zip",
        )
        refused(
            pkg("empty.cfext").also { it.writeBytes(ByteArray(10)) },
            ExtensionProblem.UNREADABLE,
            "too short",
        )
    }

    @Test
    fun refusesZip64() {
        val good = forge().bytes()
        val locator = ByteArray(20)
        locator[0] = 0x50
        locator[1] = 0x4b
        locator[2] = 0x06
        locator[3] = 0x07
        val end = good.copyOfRange(good.size - 22, good.size)
        val bytes = good.copyOf(good.size - 22) + locator + end
        refused(
            pkg("zip64.cfext").also { it.writeBytes(bytes) },
            ExtensionProblem.UNREADABLE,
            "Zip64",
        )
    }

    @Test
    fun refusesWhatItCannotRead() {
        refused(
            forge().add("secret.json", "{}", encrypted = true).writeTo(pkg()),
            ExtensionProblem.UNREADABLE,
            "is encrypted",
        )
        refused(
            forge().add("odd.json", "{}", declaredMethod = ZipForge.BZIP2).writeTo(pkg("bzip2.cfext")),
            ExtensionProblem.UNREADABLE,
            "compression method",
        )
        refused(
            forge().add("théme.json", "{}", utf8 = false).writeTo(pkg("latin.cfext")),
            ExtensionProblem.UNSAFE,
            "not UTF-8",
        )
    }

    @Test
    fun refusesAPathThatIsTooLongOrTooDeep() {
        refused(
            forge().add("themes/" + "a".repeat(ExtensionPackage.MAX_PATH), "{}").writeTo(pkg()),
            ExtensionProblem.TOO_LARGE,
            "characters",
        )
        val deep = (1..ExtensionPackage.MAX_DEPTH).joinToString("/") { "d$it" } + "/deep.json"
        refused(
            forge().add(deep, "{}").writeTo(pkg("deep.cfext")),
            ExtensionProblem.TOO_LARGE,
            "deep",
        )
    }

    @Test
    fun refusesAPackageWithoutAManifest() {
        val file = ZipForge().add("themes/midnight.json", "{}").writeTo(pkg())
        refused(file, ExtensionProblem.MALFORMED, "no extension.json")
    }

    @Test
    fun refusesAManifestThatIsTooBig() {
        val file = ZipForge()
            .add("extension.json", manifestText(), declaredSize = 128L * 1024)
            .writeTo(pkg())
        refused(file, ExtensionProblem.TOO_LARGE, "is the most")
    }

    @Test
    fun refusesAManifestFromAnotherApiOrAnotherBuild() {
        refused(
            forge(manifest = manifestText(api = "2")).writeTo(pkg()),
            ExtensionProblem.INCOMPATIBLE,
            "this app speaks 1",
        )
        refused(
            forge(manifest = manifestText(engines = ">=9.0")).writeTo(pkg("engines.cfext")),
            ExtensionProblem.INCOMPATIBLE,
            "needs CodeForge >=9.0",
        )
        refused(
            forge(manifest = manifestText(extra = "\n  \"sponsor\": \"https://example.invalid\",")).writeTo(pkg("field.cfext")),
            ExtensionProblem.MALFORMED,
            "does not know: sponsor",
        )
    }

    @Test
    fun refusesAManifestThatNamesAFileThePackageLacks() {
        val file = ZipForge().add("extension.json", manifestText()).writeTo(pkg())
        refused(file, ExtensionProblem.MALFORMED, "does not carry it")
    }

    @Test
    fun refusesAnArchiveThatDisagreesWithItself() {
        // Listed in the directory, absent from the body.
        val missing = forge().add("ghost.json", "{}", carried = false).writeTo(pkg())
        val inspection = inspect(missing)
        assertFailure(ExtensionProblem.UNSAFE, "does not carry") {
            ExtensionPackage.extract(missing, inspection, into)
        }

        // In the body, absent from the directory.
        val smuggled = forge().add("smuggled.json", "{}", listed = false).writeTo(pkg("smuggled.cfext"))
        val second = inspect(smuggled)
        assertFailure(ExtensionProblem.UNSAFE, "is not listed") {
            ExtensionPackage.extract(smuggled, second, into)
        }
    }

    @Test
    fun refusesABodyThatIsNotTheSizeTheDirectoryClaims() {
        val bigger = forge()
            .add("themes/other.json", "{\"a\":1,\"b\":2}", declaredSize = 4L)
            .writeTo(pkg())
        assertFailure(ExtensionProblem.TOO_LARGE, "more than its directory says") {
            ExtensionPackage.extract(bigger, inspect(bigger), into)
        }

        val smaller = forge()
            .add("themes/other.json", "{}", declaredSize = 4_000L)
            .writeTo(pkg("short.cfext"))
        assertFailure(ExtensionProblem.UNREADABLE, "the package's directory says") {
            ExtensionPackage.extract(smaller, inspect(smaller), temp.newFolder("second"))
        }
    }

    @Test
    fun readsTheTiersTheApiDescribes() {
        val tierOne = forge(
            manifest = manifestText(
                extra = "\n  \"main\": \"extension.js\",\n  \"activationEvents\": [\"onCommand:forge.doIt\"],",
                contributes = "{ \"commands\": [{ \"id\": \"forge.doIt\", \"title\": \"Do It\" }] }",
            ),
        ).add("extension.js", "exports.activate = () => {};").writeTo(pkg())
        val inspection = inspect(tierOne)
        assertEquals(1, inspection.manifest.tier)
        assertEquals("extension.js", inspection.manifest.main)
        assertTrue(inspection.manifest.contributes.needsHost)

        val tierZero = inspect(forge().writeTo(pkg("tier0.cfext")))
        assertEquals(0, tierZero.manifest.tier)
        assertFalse(tierZero.manifest.contributes.needsHost)
    }

    private fun assertFailure(problem: ExtensionProblem, says: String, block: () -> Unit) {
        val failure = try {
            block()
            throw AssertionError("it was accepted")
        } catch (refusal: ExtensionFailure) {
            refusal
        }
        assertEquals(describe(failure), problem, failure.problem)
        assertTrue(
            "the message does not say \"$says\": ${failure.message}",
            failure.message.orEmpty().contains(says),
        )
    }

    private companion object {
        const val THEME_CONTRIBUTION =
            "{ \"themes\": [{ \"id\": \"midnight\", \"label\": \"Midnight\", " +
                "\"dark\": true, \"path\": \"themes/midnight.json\" }] }"
    }
}
