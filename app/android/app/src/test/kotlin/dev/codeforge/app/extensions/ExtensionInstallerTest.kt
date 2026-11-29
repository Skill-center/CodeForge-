package dev.codeforge.app.extensions

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * The installer's one promise (Phase 8 W2, gate G2; docs/EXTENSION_API.md
 * §2): after any call an extension is **whole at its place or not there**.
 *
 * Every test here either installs something and finds it complete, or makes
 * the install fail somewhere and then looks at the folder — which must hold
 * no staging, no half-written copy, and, when there was a working version
 * before, exactly that version still working.
 */
class ExtensionInstallerTest {
    @get:Rule
    val temp = TemporaryFolder()

    private lateinit var root: File

    @Before
    fun setUp() {
        root = temp.newFolder("runtime")
    }

    private fun newInstaller(free: Long? = null): ExtensionInstaller =
        ExtensionInstaller(root, VERSION, freeSpace = { directory -> free ?: directory.usableSpace })

    private val extensions: File get() = File(root, "codeforge/extensions")

    private val place: File get() = File(extensions, "forge.midnight")

    /** What is in the extensions folder, staging and old copies included. */
    private fun folders(): List<String> = extensions.list().orEmpty().sorted()

    private fun assertNothingLeftBehind() {
        val leftovers = folders().filter { it.startsWith(".") }
        assertEquals("staging or old folders left", emptyList<String>(), leftovers)
    }

    private fun manifest(version: String = "1.2.0", theme: String = "themes/midnight.json"): String = """
        {
          "id": "forge.midnight",
          "version": "$version",
          "api": "1",
          "displayName": "Midnight",
          "description": "A dark theme.",
          "publisher": "forge",
          "engines": { "codeforge": ">=0.1" },
          "contributes": {
            "themes": [
              { "id": "midnight", "label": "Midnight", "dark": true, "path": "$theme" }
            ]
          }
        }
    """.trimIndent()

    private fun cfext(
        name: String = "demo.cfext",
        version: String = "1.2.0",
        theme: String = "themes/midnight.json",
        extra: String? = null,
    ): File {
        val forge = ZipForge()
            .add("extension.json", manifest(version, theme))
            .add(theme, Tier0Fixtures.theme(name = "Midnight $version"))
        if (extra != null) forge.add(extra, "{}")
        return forge.writeTo(File(temp.root, name))
    }

    private fun refusal(file: File, installer: ExtensionInstaller = newInstaller()): ExtensionFailure =
        assertThrows(ExtensionFailure::class.java) { installer.install(file) }

    @Test
    fun installsAPackageWhole() {
        val installer = newInstaller()
        val outcome = installer.install(cfext())

        assertEquals("forge.midnight", outcome.installed.id)
        assertEquals("1.2.0", outcome.installed.manifest.version)
        assertNull("nothing was replaced", outcome.replaced)
        assertEquals(2, outcome.installed.files)
        assertEquals(place, outcome.installed.directory)
        assertTrue(File(place, "extension.json").isFile)
        assertTrue(
            File(place, "themes/midnight.json").readText().contains("\"name\": \"Midnight 1.2.0\""),
        )
        assertNull("a theme needs no host", outcome.installed.main)
        assertNothingLeftBehind()

        val installed = installer.installed().single()
        assertEquals("forge.midnight", installed.id)
        assertEquals(0, installed.manifest.tier)
        assertEquals(installed.identity, ExtensionPackage.identity(cfext("again.cfext")))
        assertEquals(installed.id, installer.installed("forge.midnight")?.id)
    }

    @Test
    fun theMarkerSaysWhatWasInstalled() {
        newInstaller().install(cfext())
        val marker = File(place, ExtensionInstaller.MARKER).readLines()
            .filter { it.contains('=') }
            .associate { it.substringBefore('=') to it.substringAfter('=') }
        assertEquals("forge.midnight", marker["id"])
        assertEquals("1.2.0", marker["version"])
        assertEquals("1", marker["api"])
        assertEquals("0", marker["tier"])
        assertEquals("2", marker["files"])
        assertTrue(marker["identity"].orEmpty().matches(Regex("^[0-9a-f]{64}$")))
        assertTrue((marker["installedAt"]?.toLongOrNull() ?: 0L) > 0L)
    }

    @Test
    fun aPackageRefusedOnSightIsNeverEvenStagedFor() {
        val hostile = ZipForge()
            .add("extension.json", manifest())
            .add("themes/midnight.json", "{}")
            .add("install.sh", "#!/bin/sh\n", mode = ZipForge.EXECUTABLE)
            .writeTo(File(temp.root, "hostile.cfext"))

        val failure = refusal(hostile)
        assertEquals(ExtensionProblem.UNSAFE, failure.problem)
        assertFalse("the extensions folder was made for nothing", extensions.exists())
    }

    @Test
    fun anExtractionThatFailsLeavesNothingBehind() {
        // The directory lists a file the body does not carry: the refusal
        // comes after some files are already in staging.
        val broken = ZipForge()
            .add("extension.json", manifest())
            .add("themes/midnight.json", "{}")
            .add("ghost.json", "{}", carried = false)
            .writeTo(File(temp.root, "broken.cfext"))

        val failure = refusal(broken)
        assertEquals(ExtensionProblem.UNSAFE, failure.problem)
        assertFalse("a half-installed extension is at its place", place.exists())
        assertEquals(emptyList<String>(), folders())
    }

    @Test
    fun anUpgradeReplacesAndKeepsNothingOfTheOldCopy() {
        val installer = newInstaller()
        installer.install(cfext(version = "1.2.0", extra = "gone.json"))
        assertTrue(File(place, "gone.json").isFile)

        val outcome = installer.install(cfext(name = "v2.cfext", version = "2.0.0"))
        assertEquals("1.2.0", outcome.replaced)
        assertEquals("2.0.0", outcome.installed.manifest.version)
        assertFalse("a file of the old version survived", File(place, "gone.json").exists())
        assertTrue(
            File(place, "themes/midnight.json").readText().contains("\"name\": \"Midnight 2.0.0\""),
        )
        assertEquals(1, installer.installed().size)
        assertNothingLeftBehind()
    }

    @Test
    fun anUpgradeThatFailsLeavesTheWorkingVersionWorking() {
        val installer = newInstaller()
        installer.install(cfext(version = "1.2.0"))

        val broken = ZipForge()
            .add("extension.json", manifest(version = "2.0.0"))
            .add("themes/midnight.json", "{}")
            .add("ghost.json", "{}", carried = false)
            .writeTo(File(temp.root, "broken2.cfext"))
        refusal(broken, installer)

        val installed = installer.installed().single()
        assertEquals("1.2.0", installed.manifest.version)
        assertTrue(
            File(place, "themes/midnight.json").readText().contains("\"name\": \"Midnight 1.2.0\""),
        )
        assertNothingLeftBehind()
    }

    @Test
    fun aDeviceWithNoRoomRefusesBeforeWriting() {
        val failure = refusal(cfext(), newInstaller(free = 4 * 1024))
        assertEquals(ExtensionProblem.STORAGE, failure.problem)
        assertTrue(failure.message.orEmpty().contains("are free"))
        assertFalse(place.exists())
        assertNothingLeftBehind()
    }

    @Test
    fun removingTakesItAwayAtOnce() {
        val installer = newInstaller()
        installer.install(cfext())
        installer.remove("forge.midnight")

        assertFalse(place.exists())
        assertEquals(emptyList<ExtensionInstaller.Installed>(), installer.installed())
        assertNothingLeftBehind()

        val failure = assertThrows(ExtensionFailure::class.java) { installer.remove("forge.midnight") }
        assertEquals(ExtensionProblem.NOT_INSTALLED, failure.problem)
    }

    @Test
    fun sweepRemovesWhatAnInterruptedInstallLeft() {
        val installer = newInstaller()
        installer.install(cfext())

        File(extensions, ".staging-forge.midnight-1700000000000/themes").mkdirs()
        File(extensions, ".staging-forge.midnight-1700000000000/themes/half.json").writeText("{")
        File(extensions, ".old-forge.midnight-1700000000000").mkdirs()

        assertEquals(2, installer.sweep())
        assertEquals(listOf("forge.midnight"), folders())
        assertEquals("1.2.0", installer.installed().single().manifest.version)
    }

    @Test
    fun aFolderWithoutItsMarkerIsNotAnExtension() {
        val installer = newInstaller()
        installer.install(cfext())
        assertTrue(File(place, ExtensionInstaller.MARKER).delete())

        assertEquals(emptyList<ExtensionInstaller.Installed>(), installer.installed())
        assertNull(installer.installed("forge.midnight"))
    }

    @Test
    fun aFolderWhoseManifestNoLongerMatchesIsNotAnExtension() {
        val installer = newInstaller()
        installer.install(cfext())

        // A hand-edited copy: the marker still says 1.2.0.
        File(place, "extension.json").writeText(manifest(version = "9.9.9"))
        assertNull(installer.installed("forge.midnight"))

        // And one whose manifest no longer parses at all.
        File(place, "extension.json").writeText("{ broken")
        assertNull(installer.installed("forge.midnight"))
    }

    @Test
    fun twoExtensionsLiveSideBySide() {
        val installer = newInstaller()
        installer.install(cfext())
        val other = ZipForge()
            .add(
                "extension.json",
                manifest().replace("forge.midnight", "forge.daylight").replace("Midnight", "Daylight"),
            )
            .add("themes/midnight.json", Tier0Fixtures.theme(name = "Daylight"))
            .writeTo(File(temp.root, "other.cfext"))
        installer.install(other)

        assertEquals(listOf("forge.daylight", "forge.midnight"), folders())
        assertEquals(
            listOf("forge.daylight", "forge.midnight"),
            installer.installed().map { it.id },
        )
    }

    @Test
    fun aTierOneExtensionNamesTheFileItsHostWillRun() {
        val tierOne = """
            {
              "id": "forge.runner",
              "version": "1.0.0",
              "api": "1",
              "displayName": "Runner",
              "description": "Runs the open file.",
              "publisher": "forge",
              "engines": { "codeforge": ">=0.1" },
              "main": "out/extension.js",
              "contributes": {
                "commands": [{ "id": "forge.run", "title": "Run File" }]
              },
              "permissions": ["workspace.read"],
              "activationEvents": ["onCommand:forge.run"]
            }
        """.trimIndent()
        val file = ZipForge()
            .add("extension.json", tierOne)
            .add("out/extension.js", "exports.activate = () => {};")
            .writeTo(File(temp.root, "runner.cfext"))

        val installed = newInstaller().install(file).installed
        assertEquals(1, installed.manifest.tier)
        assertEquals(File(File(extensions, "forge.runner"), "out/extension.js"), installed.main)
        assertTrue(installed.main!!.isFile)
        assertEquals(listOf("workspace.read"), installed.manifest.permissions)
    }

    /** A manifest for forge.midnight that contributes exactly [contributes]. */
    private fun manifestWith(contributes: String, version: String = "1.2.0"): String = """
        {
          "id": "forge.midnight",
          "version": "$version",
          "api": "1",
          "displayName": "Midnight",
          "description": "A dark theme.",
          "publisher": "forge",
          "engines": { "codeforge": ">=0.1" },
          "contributes": { $contributes }
        }
    """.trimIndent()

    @Test
    fun aThemeThatFailsContrastRefusesTheWholeInstall() {
        val unreadable = ZipForge()
            .add("extension.json", manifest())
            .add("themes/midnight.json", Tier0Fixtures.theme(changed = mapOf("textSecondary" to "#3A3F4A")))
            .writeTo(File(temp.root, "dim.cfext"))

        val failure = refusal(unreadable)
        assertEquals(ExtensionProblem.MALFORMED, failure.problem)
        val said = failure.message.orEmpty()
        assertTrue(said, said.contains("textSecondary on surfaceBase is"))
        assertTrue(said, said.contains("4.5:1"))
        assertFalse("a theme nobody can read was installed", place.exists())
        assertEquals(emptyList<String>(), folders())
    }

    @Test
    fun anUpgradeWhoseThemeFailsLeavesTheWorkingVersionWorking() {
        val installer = newInstaller()
        installer.install(cfext(version = "1.2.0"))

        val dim = ZipForge()
            .add("extension.json", manifest(version = "2.0.0"))
            .add(
                "themes/midnight.json",
                Tier0Fixtures.theme(name = "Midnight 2.0.0", changed = mapOf("info" to "#1B2436")),
            )
            .writeTo(File(temp.root, "dim2.cfext"))
        val failure = refusal(dim, installer)
        assertTrue(failure.message.orEmpty().contains("info on"))

        assertEquals("1.2.0", installer.installed().single().manifest.version)
        assertNothingLeftBehind()
    }

    @Test
    fun aThemeThatContradictsItsManifestRefusesTheInstall() {
        val lying = ZipForge()
            .add("extension.json", manifest())
            .add("themes/midnight.json", Tier0Fixtures.theme(dark = false))
            .writeTo(File(temp.root, "lying.cfext"))

        val failure = refusal(lying)
        assertTrue(failure.message.orEmpty().contains("the manifest calls"))
        assertFalse(place.exists())
    }

    @Test
    fun aKeymapOnAKeyTheSystemOwnsRefusesTheInstall() {
        val stealing = ZipForge()
            .add(
                "extension.json",
                manifestWith(""" "keymaps": [{ "id": "vim", "label": "Vim", "path": "keymaps/vim.json" }] """),
            )
            .add("keymaps/vim.json", Tier0Fixtures.keymap(key = "Escape"))
            .writeTo(File(temp.root, "vim.cfext"))

        val failure = refusal(stealing)
        assertTrue(failure.message.orEmpty().contains("the system owns"))
        assertFalse(place.exists())
    }

    @Test
    fun snippetsForALanguageNobodyHasRefuseTheInstall() {
        val orphan = ZipForge()
            .add(
                "extension.json",
                manifestWith(""" "snippets": [{ "language": "cobol", "path": "snippets/cobol.json" }] """),
            )
            .add("snippets/cobol.json", Tier0Fixtures.snippets())
            .writeTo(File(temp.root, "cobol.cfext"))

        val failure = refusal(orphan)
        assertTrue(failure.message.orEmpty().contains("cobol"))
        assertFalse(place.exists())
    }

    @Test
    fun anIconAssetTheManifestNeverNamedIsStillChecked() {
        val contributes = """ "fileIcons": [{ "id": "vue", "label": "Vue", "path": "icons/set.json" }] """

        // The asset is not carried at all: the manifest never named it, so
        // only this gate can find it missing.
        val missing = ZipForge()
            .add("extension.json", manifestWith(contributes))
            .add("icons/set.json", Tier0Fixtures.icons(asset = "icons/vue.png"))
            .writeTo(File(temp.root, "icons1.cfext"))
        assertTrue(refusal(missing).message.orEmpty().contains("does not carry"))

        // And one that is carried, but is not a PNG.
        val notAPng = ZipForge()
            .add("extension.json", manifestWith(contributes))
            .add("icons/set.json", Tier0Fixtures.icons(asset = "icons/vue.png"))
            .add("icons/vue.png", "<svg/>")
            .writeTo(File(temp.root, "icons2.cfext"))
        assertTrue(refusal(notAPng).message.orEmpty().contains("is not a PNG"))

        // A real one installs, and the gate reads it.
        val good = ZipForge()
            .add("extension.json", manifestWith(contributes))
            .add("icons/set.json", Tier0Fixtures.icons(asset = "icons/vue.png"))
            .add(ZipForge.Member(name = "icons/vue.png", bytes = Tier0Fixtures.PNG))
            .writeTo(File(temp.root, "icons3.cfext"))
        assertEquals("forge.midnight", newInstaller().install(good).installed.id)
        assertNothingLeftBehind()
    }

    private companion object {
        /** The build the tests pretend to be: the app's own version. */
        const val VERSION = "0.1.0"
    }
}
