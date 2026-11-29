package dev.codeforge.app.extensions

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * The Tier 0 readers and the gate that runs them at install (Phase 8 W3,
 * gate G3; docs/EXTENSION_API.md §4.1).
 *
 * The theme tests measure the app's own dark palette, because the standard
 * an extension is held to is the standard CodeForge holds itself to: if a
 * change to these colours would fail the gate, this file goes red next to
 * `contrast_test.dart` and the two say the same thing.
 *
 * The rest are the rules a Tier 0 file has to keep, each made wrong one at a
 * time, and each refusal checked for the sentence a package author could act
 * on. The last group runs [Tier0.check] over a real folder, which is what
 * the installer does between unpacking and the marker.
 */
class Tier0ContentTest {
    @get:Rule
    val temp = TemporaryFolder()

    private fun refused(body: () -> Unit): String {
        val failure = assertThrows(ExtensionFailure::class.java) { body() }
        return failure.message.orEmpty()
    }

    private fun problemOf(body: () -> Unit): ExtensionProblem =
        assertThrows(ExtensionFailure::class.java) { body() }.problem

    // ---------------------------------------------------------------- themes

    @Test
    fun theAppsOwnPaletteIsAThemeAnExtensionCouldShip() {
        val theme = ExtensionTheme.parse(Tier0Fixtures.theme(), "themes/midnight.json", dark = true)

        assertEquals("Midnight", theme.name)
        assertTrue(theme.dark)
        assertEquals(ExtensionTheme.COLORS.size, theme.colors.size)
        val audit = theme.audit()
        assertEquals(ExtensionTheme.PAIRS, audit.size)
        for (pair in audit) {
            assertTrue("$pair", pair.passes)
        }
    }

    @Test
    fun aDimTextColourIsRefusedWithThePairNamed() {
        val said = refused {
            ExtensionTheme.parse(
                Tier0Fixtures.theme(changed = mapOf("textSecondary" to "#3A3F4A")),
                "themes/midnight.json",
            )
        }
        assertTrue(said, said.contains("textSecondary on surfaceBase is"))
        assertTrue(said, said.matches(Regex(".*is \\d+\\.\\d\\d:1.*", RegexOption.DOT_MATCHES_ALL)))
        assertTrue(said, said.contains("4.5:1"))
        assertTrue(said, said.contains("Midnight"))
    }

    @Test
    fun aSyntaxColourIsMeasuredOnTheEditorSurface() {
        val said = refused {
            ExtensionTheme.parse(
                Tier0Fixtures.theme(changed = mapOf("syntaxComment" to "#15181E")),
                "themes/midnight.json",
            )
        }
        assertTrue(said, said.contains("syntaxComment on surfaceSunken"))
    }

    @Test
    fun aSeeThroughForegroundIsMeasuredOverTheSurface() {
        // White would be 19:1 on this surface; at 12% opacity the eye gets
        // dark grey, and so does the gate.
        assertTrue(ExtensionTheme.contrast(0xFFFFFFFF.toInt(), 0xFF0B0D10.toInt()) > 18.0)
        val said = refused {
            ExtensionTheme.parse(
                Tier0Fixtures.theme(changed = mapOf("syntaxComment" to "#FFFFFF20")),
                "themes/midnight.json",
            )
        }
        assertTrue(said, said.contains("syntaxComment on surfaceSunken"))
    }

    @Test
    fun aSeeThroughSurfaceIsRefusedOutright() {
        val said = refused {
            ExtensionTheme.parse(
                Tier0Fixtures.theme(changed = mapOf("surfacePanel" to "#16192080")),
                "themes/midnight.json",
            )
        }
        assertTrue(said, said.contains("surfacePanel is see-through"))
    }

    @Test
    fun aThemeSetsEveryColourAndNoOthers() {
        val missing = Tier0Fixtures.theme().replace("\"syntaxType\": \"#FFCB6B\",\n", "")
        assertTrue(refused { ExtensionTheme.parse(missing, "t.json") }.contains("syntaxType"))

        val extra = Tier0Fixtures.theme().replace(
            "\"surfaceBase\": \"#0F1115\",",
            "\"surfaceBase\": \"#0F1115\",\n    \"surfaceGlass\": \"#112233\",",
        )
        assertTrue(refused { ExtensionTheme.parse(extra, "t.json") }.contains("surfaceGlass"))

        val notHex = Tier0Fixtures.theme(changed = mapOf("info" to "cornflowerblue"))
        assertTrue(refused { ExtensionTheme.parse(notHex, "t.json") }.contains("#RRGGBB"))
    }

    @Test
    fun aLaterThemeSchemaIsIncompatibleNotMalformed() {
        assertEquals(
            ExtensionProblem.INCOMPATIBLE,
            problemOf { ExtensionTheme.parse(Tier0Fixtures.theme(schema = 2), "t.json") },
        )
    }

    @Test
    fun theManifestAndTheFileHaveToAgreeOnTheBrightness() {
        val said = refused {
            ExtensionTheme.parse(Tier0Fixtures.theme(dark = false), "themes/x.json", dark = true)
        }
        assertTrue(said, said.contains("the manifest calls"))
        assertTrue(said, said.contains("light"))
    }

    @Test
    fun theArithmeticIsTheWcagOne() {
        assertEquals(21.0, ExtensionTheme.contrast(0xFF000000.toInt(), 0xFFFFFFFF.toInt()), 0.01)
        assertEquals(21.0, ExtensionTheme.contrast(0xFFFFFFFF.toInt(), 0xFF000000.toInt()), 0.01)
        assertEquals(1.0, ExtensionTheme.contrast(0xFF336699.toInt(), 0xFF336699.toInt()), 0.0001)
        assertEquals(1.0, ExtensionTheme.luminance(0xFFFFFFFF.toInt()), 0.0001)
        assertEquals(0.0, ExtensionTheme.luminance(0xFF000000.toInt()), 0.0001)
        assertEquals(0xFFFF7A45.toInt(), ExtensionTheme.argb("#FF7A45"))
        assertEquals(0x24FF7A45, ExtensionTheme.argb("#FF7A4524"))
        assertEquals("4.50", ExtensionTheme.round(4.5))
        assertEquals("3.12", ExtensionTheme.round(3.1234))
    }

    // -------------------------------------------------------------- snippets

    @Test
    fun aGoodSnippetFileKeepsItsFieldsInOrder() {
        val file = SnippetFile.parse(
            Tier0Fixtures.snippets(body = "def \${name}(\${arguments}):"),
            "snippets/python.json",
        )
        assertEquals(1, file.snippets.size)
        assertEquals(listOf("name", "arguments"), file.snippets.single().fields)
    }

    @Test
    fun aNumberedFieldIsRefusedAndToldWhy() {
        val said = refused {
            SnippetFile.parse(Tier0Fixtures.snippets(body = "def \${1:name}():"), "s.json")
        }
        assertTrue(said, said.contains("named, not numbered"))
        assertTrue(said, said.contains("the order they are written"))
    }

    @Test
    fun aLoneDollarIsRefusedAndAnEscapedOneIsNot() {
        assertTrue(
            refused { SnippetFile.parse(Tier0Fixtures.snippets(body = "total = \$amount"), "s.json") }
                .contains("is not a field"),
        )
        val escaped = SnippetFile.parse(
            Tier0Fixtures.snippets(body = "total = \\\\\$amount"),
            "s.json",
        )
        assertEquals(emptyList<String>(), escaped.snippets.single().fields)
    }

    @Test
    fun theSamePrefixTwiceIsRefused() {
        val twice = Tier0Fixtures.snippets().replace(
            "\"snippets\": [",
            "\"snippets\": [\n    { \"prefix\": \"def\", \"label\": \"x\", \"body\": [\"x\"] },",
        )
        assertTrue(refused { SnippetFile.parse(twice, "s.json") }.contains("twice"))
    }

    // --------------------------------------------------------------- keymaps

    @Test
    fun aKeyTheSystemOwnsIsRefused() {
        for (key in listOf("Escape", "Tab", "Mod-c", "Ctrl-v")) {
            val said = refused { KeymapFile.parse(Tier0Fixtures.keymap(key = key), "k.json") }
            assertTrue("$key: $said", said.contains("the system owns"))
        }
    }

    @Test
    fun modifiersAreWrittenInOneOrderOnceEach() {
        assertTrue(
            refused { KeymapFile.parse(Tier0Fixtures.keymap(key = "Shift-Mod-q"), "k.json") }
                .contains("out of order"),
        )
        assertTrue(
            refused { KeymapFile.parse(Tier0Fixtures.keymap(key = "Alt-Alt-q"), "k.json") }
                .contains("twice"),
        )
        assertTrue(
            refused { KeymapFile.parse(Tier0Fixtures.keymap(key = "Mod-Ctrl-q"), "k.json") }
                .contains("Mod is Ctrl"),
        )
    }

    @Test
    fun aBareLetterIsRefusedAndAFunctionKeyIsNot() {
        assertTrue(
            refused { KeymapFile.parse(Tier0Fixtures.keymap(key = "q"), "k.json") }
                .contains("needs a modifier"),
        )
        assertEquals(1, KeymapFile.parse(Tier0Fixtures.keymap(key = "F9"), "k.json").bindings.size)
        assertEquals(
            1,
            KeymapFile.parse(Tier0Fixtures.keymap(key = "Mod-Alt-ArrowUp"), "k.json").bindings.size,
        )
    }

    @Test
    fun onlyACommandThisAppHasMayBeBound() {
        assertTrue(
            refused { KeymapFile.parse(Tier0Fixtures.keymap(command = "launchMissiles"), "k.json") }
                .contains("launchMissiles"),
        )
        assertTrue(
            refused { KeymapFile.parse(Tier0Fixtures.keymap(command = "focus"), "k.json") }
                .contains("not a key"),
        )
    }

    // ------------------------------------------------------------ file icons

    @Test
    fun anIconIsOneGlyphOrOneAssetAndIsUsed() {
        val both = Tier0Fixtures.icons().replace(
            "\"settings\": { \"glyph\": \"config\" }",
            "\"settings\": { \"glyph\": \"config\", \"asset\": \"a.png\" }",
        )
        assertTrue(refused { IconSetFile.parse(both, "i.json") }.contains("not both"))

        val unknown = Tier0Fixtures.icons().replace("\"config\"", "\"hologram\"")
        assertTrue(refused { IconSetFile.parse(unknown, "i.json") }.contains("hologram"))

        val spare = Tier0Fixtures.icons().replace(
            "\"settings\": { \"glyph\": \"config\" }",
            "\"settings\": { \"glyph\": \"config\" },\n    \"spare\": { \"glyph\": \"file\" }",
        )
        assertTrue(refused { IconSetFile.parse(spare, "i.json") }.contains("never used"))
    }

    @Test
    fun anAssetIsAPlainRelativePng() {
        val set = IconSetFile.parse(Tier0Fixtures.icons(asset = "icons/vue.png"), "i.json")
        assertEquals(listOf("icons/vue.png"), set.assets())

        assertEquals(
            ExtensionProblem.UNSAFE,
            problemOf { IconSetFile.parse(Tier0Fixtures.icons(asset = "../x.png"), "i.json") },
        )
        assertTrue(
            refused { IconSetFile.parse(Tier0Fixtures.icons(asset = "icons/vue.svg"), "i.json") }
                .contains(".png"),
        )
    }

    // ------------------------------------------------------------- languages

    @Test
    fun aGoodLanguageParses() {
        val spec = LanguageSpec.parse(Tier0Fixtures.language(), "languages/toml.json")
        assertEquals("toml", spec.name)
        assertEquals(listOf("true", "false"), spec.keywords)
        assertEquals("#", spec.lineComment)
        assertEquals("\\", spec.strings.single().escape)
        assertEquals(listOf("[]", "{}"), spec.brackets)
        assertEquals(2, spec.indentUnit)
        assertFalse(spec.isSilent)
    }

    @Test
    fun aKeywordIsOneWordAndNeverAPattern() {
        val pattern = Tier0Fixtures.language().replace("\"true\"", "\"(a|b)+ c\"")
        assertTrue(refused { LanguageSpec.parse(pattern, "l.json") }.contains("is not one word"))

        val twice = Tier0Fixtures.language().replace("\"false\"", "\"true\"")
        assertTrue(refused { LanguageSpec.parse(twice, "l.json") }.contains("twice"))
    }

    @Test
    fun aDefinitionThatColoursNothingIsRefused() {
        val blank = """{ "schema": 1, "name": "blank", "numbers": false }"""
        assertTrue(refused { LanguageSpec.parse(blank, "l.json") }.contains("colours nothing"))
    }

    @Test
    fun anIndentUnitIsOneToEightSpaces() {
        val wide = Tier0Fixtures.language().replace("\"unit\": 2", "\"unit\": 9")
        assertTrue(refused { LanguageSpec.parse(wide, "l.json") }.contains("1 to 8"))
    }

    // ------------------------------------------------------------- the gate

    private fun folderWith(contributes: String, files: Map<String, String>): Pair<File, ExtensionManifest> {
        val root = temp.newFolder()
        for ((path, text) in files) {
            val file = File(root, path)
            file.parentFile?.mkdirs()
            file.writeText(text)
        }
        val manifest = ExtensionManifest.parse(
            """
            {
              "id": "forge.kit",
              "version": "1.0.0",
              "api": "1",
              "displayName": "Kit",
              "description": "Everything Tier 0 can be.",
              "publisher": "forge",
              "engines": { "codeforge": ">=0.1" },
              "contributes": { $contributes }
            }
            """.trimIndent(),
            "0.1.0",
        )
        return root to manifest
    }

    @Test
    fun theGateReadsEveryContributedFile() {
        val (root, manifest) = folderWith(
            contributes = """
                "themes": [{ "id": "midnight", "label": "Midnight", "dark": true, "path": "themes/m.json" }],
                "snippets": [{ "language": "toml", "path": "snippets/toml.json" }],
                "keymaps": [{ "id": "vim", "label": "Vim", "path": "keymaps/vim.json" }],
                "fileIcons": [{ "id": "set", "label": "Set", "path": "icons/set.json" }],
                "languages": [{ "id": "toml", "label": "TOML", "path": "languages/toml.json", "extensions": [".toml"] }]
            """.trimIndent(),
            files = mapOf(
                "themes/m.json" to Tier0Fixtures.theme(),
                "snippets/toml.json" to Tier0Fixtures.snippets(),
                "keymaps/vim.json" to Tier0Fixtures.keymap(),
                "icons/set.json" to Tier0Fixtures.icons(),
                "languages/toml.json" to Tier0Fixtures.language(),
            ),
        )

        val content = Tier0.check(root, manifest)
        assertFalse(content.isEmpty)
        assertEquals("Midnight", content.themes.single().name)
        assertEquals("def", content.snippets.single().snippets.single().prefix)
        assertEquals("save", content.keymaps.single().bindings.single().command)
        assertEquals("toml", content.languages.single().name)
        assertNull(content.icons.single().icons["settings"]?.asset)
    }

    @Test
    fun snippetsMayNameALanguageTheSamePackageContributes() {
        val (root, manifest) = folderWith(
            contributes = """
                "snippets": [{ "language": "cobol", "path": "snippets/cobol.json" }]
            """.trimIndent(),
            files = mapOf("snippets/cobol.json" to Tier0Fixtures.snippets()),
        )
        val said = refused { Tier0.check(root, manifest) }
        assertTrue(said, said.contains("cobol"))
        assertTrue(said, said.contains("nor one this extension contributes"))
    }

    @Test
    fun aLanguageTheEditorAlreadyHasIsRefused() {
        val (root, manifest) = folderWith(
            contributes = """
                "languages": [{ "id": "python", "label": "Python", "path": "languages/p.json", "extensions": [".py"] }]
            """.trimIndent(),
            files = mapOf("languages/p.json" to Tier0Fixtures.language(name = "python")),
        )
        val said = refused { Tier0.check(root, manifest) }
        assertTrue(said, said.contains("the editor already has"))
    }

    @Test
    fun aLanguageFileThatDisagreesWithItsManifestIsRefused() {
        val (root, manifest) = folderWith(
            contributes = """
                "languages": [{ "id": "toml", "label": "TOML", "path": "languages/t.json", "extensions": [".toml"] }]
            """.trimIndent(),
            files = mapOf("languages/t.json" to Tier0Fixtures.language(name = "ini")),
        )
        val said = refused { Tier0.check(root, manifest) }
        assertTrue(said, said.contains("calls itself \"ini\""))
    }

    @Test
    fun aFileTheManifestNamesButThePackageDoesNotCarryIsRefused() {
        val (root, manifest) = folderWith(
            contributes = """
                "themes": [{ "id": "midnight", "label": "Midnight", "dark": true, "path": "themes/m.json" }]
            """.trimIndent(),
            files = emptyMap(),
        )
        val said = refused { Tier0.check(root, manifest) }
        assertTrue(said, said.contains("does not carry themes/m.json"))
    }

    @Test
    fun aFilePastItsKindsCapIsRefusedBySize() {
        val (root, manifest) = folderWith(
            contributes = """
                "keymaps": [{ "id": "vim", "label": "Vim", "path": "keymaps/vim.json" }]
            """.trimIndent(),
            files = mapOf("keymaps/vim.json" to " ".repeat(Tier0.MAX_KEYMAP_BYTES + 1)),
        )
        assertEquals(ExtensionProblem.TOO_LARGE, problemOf { Tier0.check(root, manifest) })
    }
}
