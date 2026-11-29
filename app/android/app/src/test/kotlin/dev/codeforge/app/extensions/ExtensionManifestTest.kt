package dev.codeforge.app.extensions

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The manifest's rules on the installer's side (Phase 8 W2;
 * docs/EXTENSION_API.md §3). The same rules are tested in Dart
 * (`test/core/extension_manifest_test.dart`), which also holds the two
 * vocabularies equal; this suite is what refuses a package before it is
 * unpacked.
 */
class ExtensionManifestTest {
    private fun parse(text: String): ExtensionManifest = ExtensionManifest.parse(text, VERSION)

    private fun refused(text: String, problem: ExtensionProblem, says: String): String {
        val failure = try {
            parse(text)
            throw AssertionError("it was accepted")
        } catch (refusal: ExtensionFailure) {
            refusal
        }
        assertEquals("${failure.problem.code}: ${failure.message}", problem, failure.problem)
        assertTrue(
            "the message does not say \"$says\": ${failure.message}",
            failure.message.orEmpty().contains(says),
        )
        return failure.message.orEmpty()
    }

    /** The manifest of EXTENSION_API §3, with [extra] fields and [contributes]. */
    private fun manifest(
        id: String = "forge.python-snippets",
        version: String = "1.0.0",
        api: String = "1",
        publisher: String = "forge",
        engines: String = ">=0.1",
        displayName: String = "Python Snippets",
        extra: String = """
          "main": "extension.js",
          "permissions": ["workspace.read"],
          "activationEvents": ["onLanguage:python", "onCommand:py.runFile"],
        """,
        contributes: String = """
          {
            "snippets": [{ "language": "python", "path": "snippets.json" }],
            "commands": [{ "id": "py.runFile", "title": "Run Python File", "category": "Python" }]
          }
        """,
    ): String = """
        {
          "id": "$id",
          "version": "$version",
          "api": "$api",
          "displayName": "$displayName",
          "description": "Snippets for Python, and a command to run the open file.",
          "publisher": "$publisher",
          "engines": { "codeforge": "$engines" },
          $extra
          "contributes": $contributes
        }
    """.trimIndent()

    @Test
    fun readsTheManifestTheApiDescribes() {
        val manifest = parse(manifest())
        assertEquals("forge.python-snippets", manifest.id)
        assertEquals("forge", manifest.publisher)
        assertEquals("1.0.0", manifest.version)
        assertEquals(ExtensionManifest.API, manifest.api)
        assertEquals(">=0.1", manifest.engines)
        assertEquals("extension.js", manifest.main)
        assertEquals(listOf("workspace.read"), manifest.permissions)
        assertEquals(listOf("python"), manifest.contributes.snippets.map { it.language })
        assertEquals("py.runFile", manifest.contributes.commands.single().id)
        assertEquals("Python", manifest.contributes.commands.single().category)
        assertEquals(1, manifest.tier)
        assertEquals(listOf("snippets.json"), manifest.contributes.paths())
    }

    @Test
    fun aFieldThisVersionDoesNotKnowIsRefused() {
        val message = refused(
            manifest(extra = "\"main\": \"extension.js\",\n  \"sponsor\": \"https://example.invalid\",\n  \"activationEvents\": [\"onStartupFinished\"],"),
            ExtensionProblem.MALFORMED,
            "does not know: sponsor",
        )
        assertTrue(message.contains("extension.json"))

        refused(
            manifest(contributes = "{ \"debuggers\": [] }"),
            ExtensionProblem.MALFORMED,
            "contributes has a field this version does not know: debuggers",
        )
        refused(
            manifest(
                contributes = """
                  {
                    "snippets": [{ "language": "python", "path": "s.json", "scope": "global" }]
                  }
                """,
            ),
            ExtensionProblem.MALFORMED,
            "does not know: scope",
        )
    }

    @Test
    fun theIdIsReverseDnsAndBeginsWithThePublisher() {
        refused(manifest(id = "snippets"), ExtensionProblem.MALFORMED, "is not an id")
        refused(manifest(id = "Forge.Snippets"), ExtensionProblem.MALFORMED, "is not an id")
        refused(manifest(id = "../../etc/passwd"), ExtensionProblem.MALFORMED, "is not an id")
        refused(manifest(publisher = "Forge"), ExtensionProblem.MALFORMED, "is not a publisher")
        refused(
            manifest(id = "other.snippets"),
            ExtensionProblem.MALFORMED,
            "does not begin with the publisher",
        )
    }

    @Test
    fun theVersionIsSemVer() {
        refused(manifest(version = "1.0"), ExtensionProblem.MALFORMED, "is not a version")
        refused(manifest(version = "v1.0.0"), ExtensionProblem.MALFORMED, "is not a version")
        assertEquals("1.0.0-beta.1", parse(manifest(version = "1.0.0-beta.1")).version)
    }

    @Test
    fun whatTheUserReadsIsShortAndPlain() {
        refused(manifest(displayName = ""), ExtensionProblem.MALFORMED, "is empty or longer")
        refused(manifest(displayName = "x".repeat(61)), ExtensionProblem.MALFORMED, "is empty or longer")
    }

    @Test
    fun anotherApiOrAnotherBuildIsIncompatibleNotMalformed() {
        val message = refused(manifest(api = "2"), ExtensionProblem.INCOMPATIBLE, "this app speaks 1")
        assertTrue(message.contains("API 2"))
        refused(manifest(engines = ">=9.0"), ExtensionProblem.INCOMPATIBLE, "needs CodeForge >=9.0")
        refused(manifest(engines = "^0.1"), ExtensionProblem.MALFORMED, "engines.codeforge is")
    }

    @Test
    fun theComparisonIsByNumberNotByText() {
        assertTrue(ExtensionManifest.satisfies(">=0.9", "0.10.0"))
        assertTrue(ExtensionManifest.satisfies(">=1.0", "1.0.0"))
        assertTrue(ExtensionManifest.satisfies(">=0.1", "0.1.0"))
        assertFalse(ExtensionManifest.satisfies(">=0.10", "0.9.0"))
        assertFalse(ExtensionManifest.satisfies(">=1.0.1", "1.0.0"))
    }

    @Test
    fun thePermissionsAreAClosedSet() {
        assertEquals(
            setOf("workspace.read", "workspace.write", "editor.write"),
            ExtensionManifest.PERMISSIONS,
        )
        for (asked in listOf("terminal.spawn", "network", "workspace.*", "WORKSPACE.READ")) {
            val message = refused(
                manifest(
                    extra = "\"main\": \"extension.js\",\n  \"permissions\": [\"$asked\"],\n  " +
                        "\"activationEvents\": [\"onCommand:py.runFile\"],",
                ),
                ExtensionProblem.MALFORMED,
                asked,
            )
            assertTrue(message.contains("workspace.read"))
        }
        refused(
            manifest(
                extra = "\"main\": \"extension.js\",\n  \"permissions\": [\"workspace.read\", \"workspace.read\"],\n  " +
                    "\"activationEvents\": [\"onCommand:py.runFile\"],",
            ),
            ExtensionProblem.MALFORMED,
            "asked for twice",
        )
    }

    @Test
    fun codeAndTheEventsThatStartItMustAgree() {
        refused(
            manifest(extra = "\"activationEvents\": [\"onCommand:py.runFile\"],"),
            ExtensionProblem.MALFORMED,
            "names no main",
        )
        refused(
            manifest(extra = "\"main\": \"extension.js\","),
            ExtensionProblem.MALFORMED,
            "could never start",
        )
        refused(
            manifest(extra = "\"main\": \"extension.js\",\n  \"activationEvents\": [\"*\"],"),
            ExtensionProblem.MALFORMED,
            "is not an activation event",
        )
        refused(
            manifest(extra = "\"main\": \"extension.js\",\n  \"activationEvents\": [\"onCommand:py.other\"],"),
            ExtensionProblem.MALFORMED,
            "does not contribute",
        )
    }

    @Test
    fun mainStaysInsideThePackage() {
        for (main in listOf("/usr/bin/node", "../../etc/passwd", "dir\\\\main.js", "")) {
            refused(
                manifest(
                    extra = "\"main\": \"$main\",\n  \"activationEvents\": [\"onCommand:py.runFile\"],",
                ),
                ExtensionProblem.UNSAFE,
                "not a plain relative path",
            )
        }
    }

    @Test
    fun aTierZeroExtensionNeedsNoCodeAndNoEvents() {
        val theme = parse(
            manifest(
                extra = "",
                contributes = """
                  {
                    "themes": [
                      { "id": "midnight", "label": "Midnight", "dark": true, "path": "t.json" }
                    ],
                    "keymaps": [{ "id": "vim", "label": "Vim", "path": "keys.json" }]
                  }
                """,
            ),
        )
        assertEquals(0, theme.tier)
        assertNull(theme.main)
        assertTrue(theme.permissions.isEmpty())
        assertTrue(theme.activationEvents.isEmpty())
        assertEquals(listOf("t.json", "keys.json"), theme.contributes.paths())

        refused(
            manifest(
                extra = "\"main\": \"extension.js\",",
                contributes = "{ \"themes\": [{ \"id\": \"m\", \"label\": \"M\", \"dark\": false, \"path\": \"t.json\" }] }",
            ),
            ExtensionProblem.MALFORMED,
            "nothing that runs code",
        )
    }

    @Test
    fun anExtensionThatContributesNothingIsRefused() {
        refused(manifest(extra = "", contributes = "{}"), ExtensionProblem.MALFORMED, "contributes nothing")
        refused(manifest(extra = "", contributes = "[]"), ExtensionProblem.MALFORMED, "not an object")
    }

    @Test
    fun whatIsNotAManifestAtAllIsRefused() {
        refused("{", ExtensionProblem.MALFORMED, "is not JSON")
        refused("[]", ExtensionProblem.MALFORMED, "is not an object")
        refused("{}", ExtensionProblem.MALFORMED, "api is missing")
    }

    @Test
    fun aListHasACeiling() {
        val snippets = (1..65).joinToString(", ") { "{ \"language\": \"python\", \"path\": \"s$it.json\" }" }
        refused(
            manifest(extra = "", contributes = "{ \"snippets\": [$snippets] }"),
            ExtensionProblem.TOO_LARGE,
            "is the most",
        )
    }

    private companion object {
        /** The build the tests pretend to be: the app's own version. */
        const val VERSION = "0.1.0"
    }
}
