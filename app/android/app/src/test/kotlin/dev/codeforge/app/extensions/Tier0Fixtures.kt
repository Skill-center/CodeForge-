package dev.codeforge.app.extensions

/**
 * Tier 0 files that are right, so a test only has to say what it made wrong
 * (Phase 8 W3).
 *
 * The theme here is the app's own dark palette, copied from
 * `lib/design_system/tokens/colors.dart`. That is the point: the fixture an
 * installer test installs is a palette CodeForge actually ships, so a change
 * to the contrast gate that would refuse our own colours turns these tests
 * red as well as `contrast_test.dart`.
 */
object Tier0Fixtures {
    /** `CfColors.dark`, written the way a theme file writes it. */
    val FORGE_DARK = linkedMapOf(
        "surfaceBase" to "#0F1115",
        "surfacePanel" to "#161920",
        "surfaceRaised" to "#1D2129",
        "surfaceSunken" to "#0B0D10",
        "borderSubtle" to "#262B35",
        "borderStrong" to "#39404D",
        "textPrimary" to "#E8EAF0",
        "textSecondary" to "#9AA1B0",
        "textDisabled" to "#5C6270",
        "accentEmber" to "#FF7A45",
        "accentEmberSoft" to "#FF7A4524",
        "onAccent" to "#1A0E06",
        "success" to "#4ADE80",
        "warning" to "#FBBF24",
        "danger" to "#F87171",
        "info" to "#60A5FA",
        "syntaxKeyword" to "#C792EA",
        "syntaxString" to "#A5D6A7",
        "syntaxNumber" to "#F78C6C",
        "syntaxFunction" to "#82AAFF",
        "syntaxType" to "#FFCB6B",
        "syntaxComment" to "#8A93A6",
        "syntaxOperator" to "#89DDFF",
    )

    /** The eight bytes a PNG starts with, and nothing a decoder would need. */
    val PNG = byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10) + ByteArray(16)

    /** A theme file, optionally with some colours [changed] or a field [extra]. */
    fun theme(
        name: String = "Midnight",
        dark: Boolean = true,
        changed: Map<String, String> = emptyMap(),
        schema: Int = 1,
        extra: String = "",
    ): String {
        val colors = LinkedHashMap(FORGE_DARK)
        colors.putAll(changed)
        val body = colors.entries.joinToString(",\n    ") { "\"${it.key}\": \"${it.value}\"" }
        return """
            {
              "schema": $schema,$extra
              "name": "$name",
              "dark": $dark,
              "colors": {
                $body
              }
            }
        """.trimIndent()
    }

    /** A snippets file with one snippet, or whatever [body] is given. */
    fun snippets(prefix: String = "def", body: String = "def \${name}():"): String = """
        {
          "schema": 1,
          "snippets": [
            {
              "prefix": "$prefix",
              "label": "a function",
              "description": "A function with a body.",
              "body": ["$body"]
            }
          ]
        }
    """.trimIndent()

    /** A keymap with one binding. */
    fun keymap(key: String = "Mod-Alt-s", command: String = "save"): String = """
        {
          "schema": 1,
          "bindings": [{ "key": "$key", "command": "$command" }]
        }
    """.trimIndent()

    /** A file-icon set: one glyph, and one asset when [asset] is given. */
    fun icons(asset: String? = null): String {
        val table = if (asset == null) {
            "\"settings\": { \"glyph\": \"config\" }"
        } else {
            "\"settings\": { \"glyph\": \"config\" },\n    \"vue\": { \"asset\": \"$asset\" }"
        }
        val extensions = if (asset == null) "" else ",\n    \"vue\": \"vue\""
        return """
            {
              "schema": 1,
              "icons": {
                $table
              },
              "names": { "Dockerfile": "settings" },
              "extensions": { "conf": "settings"$extensions }
            }
        """.trimIndent()
    }

    /** A simple language definition. */
    fun language(name: String = "toml"): String = """
        {
          "schema": 1,
          "name": "$name",
          "lineComment": "#",
          "keywords": ["true", "false"],
          "strings": [{ "start": "\"", "end": "\"", "escape": "\\" }],
          "brackets": ["[]", "{}"],
          "indent": { "unit": 2, "increase": ["["], "decrease": ["]"] }
        }
    """.trimIndent()
}
