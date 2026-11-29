package dev.codeforge.app.extensions

import dev.codeforge.app.search.MiniJson
import java.io.File
import java.io.IOException

/**
 * The files a Tier 0 extension carries — snippets, a keymap, a file-icon set,
 * a language definition — and the gate that reads all of them, with the
 * themes, before an install is allowed to finish (Phase 8 W3;
 * docs/EXTENSION_API.md §4.1).
 *
 * **Why the gate is at install and not at load.** A Tier 0 extension is data,
 * and data that is wrong is only discovered when something tries to use it —
 * which, for a theme or a keymap, is the moment the user turns it on, when
 * the app is already repainting. Reading every contributed file while the
 * package is still in the staging folder moves that discovery to the one
 * place where the answer can be "no" and nothing is left behind
 * ([ExtensionInstaller]). An extension that installs, then, is one whose
 * every file this build can read.
 *
 * **No package ever hands us a pattern.** A language definition is lists of
 * literal words and literal delimiters, never a regular expression, and a
 * snippet body uses the editor's own `${name}` fields and nothing else.
 * Compiling a stranger's regex in the editor page would put a catastrophic
 * backtrack one keystroke away from the user's text, and no amount of
 * reviewing packages would find it. The cost of the rule is that a language
 * definition cannot express everything; that is written down
 * (EXTENSION_API §4.1) rather than paid for in frozen frames.
 *
 * Three vocabularies here are Dart's, mirrored: [COMMANDS] from the editor
 * protocol, [GLYPHS] from the file-glyph tokens, and [LANGUAGES] from the
 * languages the page can highlight. `extension_tier0_test.dart` holds each
 * equal to its original, so one cannot drift from the other.
 */
object Tier0 {
    /** Per-kind size caps, well under the package's own 8 MiB per file. */
    const val MAX_THEME_BYTES = 128 * 1024
    const val MAX_SNIPPETS_BYTES = 256 * 1024
    const val MAX_KEYMAP_BYTES = 64 * 1024
    const val MAX_ICONS_BYTES = 128 * 1024
    const val MAX_LANGUAGE_BYTES = 256 * 1024

    /** One file-icon image. Small on purpose: these are drawn at 16 dp. */
    const val MAX_ICON_ASSET_BYTES = 64 * 1024

    /** The eight bytes every PNG starts with. */
    private val PNG = byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10)

    /**
     * Editor commands and app shortcuts a keymap may bind — `appShortcuts` +
     * `editorCommands` of `lib/core/editor/protocol.dart`, less [UNBINDABLE].
     */
    val COMMANDS = setOf(
        // appShortcuts
        "save", "saveAs", "palette", "closeTab", "nextTab", "previousTab",
        "newFile", "find", "replace", "gotoLine", "goToFile", "problems",
        // editorCommands
        "undo", "redo", "indentMore", "indentLess", "insertIndent", "selectAll",
        "cursorCharLeft", "cursorCharRight", "cursorLineUp", "cursorLineDown",
        "cursorLineStart", "cursorLineEnd", "toggleComment", "selectNextOccurrence",
        "openSearch", "closeSearch", "findNext", "findPrevious", "replaceNext",
        "replaceAll", "goToDefinition", "renameSymbol", "showHover",
        "startCompletion", "acceptCompletion", "revertChunk",
    )

    /**
     * Protocol commands that exist but are not keys: the host moves focus
     * into and out of the page itself, and a keymap that could steal it
     * would be a keymap that can take the keyboard away.
     */
    val UNBINDABLE = setOf("focus", "blur")

    /**
     * Keys the system owns. Some belong to the platform's text editing, some
     * to the editor's own structure; either way a package may not have them,
     * because a user who rebinds Escape cannot get out of the dialog that
     * would let them change it back.
     */
    val RESERVED = setOf(
        "Escape", "Tab", "Shift-Tab", "Enter", "Shift-Enter", "Backspace", "Delete",
        "Mod-a", "Mod-c", "Mod-x", "Mod-v", "Mod-z", "Mod-Shift-z", "Mod-y",
        "Ctrl-a", "Ctrl-c", "Ctrl-x", "Ctrl-v", "Ctrl-z", "Ctrl-Shift-z", "Ctrl-y",
    )

    /** The glyphs the app draws — the keys of `CfFileGlyphs.all`. */
    val GLYPHS = setOf(
        "file", "text", "dart", "javascript", "typescript", "python", "kotlin",
        "go", "rust", "cFamily", "java", "json", "yaml", "markdown", "markup",
        "css", "shell", "config", "image", "lock", "git",
    )

    /** Languages the editor page already highlights — `editorLanguageIds`. */
    val LANGUAGES = setOf(
        "plaintext", "javascript", "jsx", "typescript", "tsx",
        "python", "json", "html", "css", "markdown",
    )

    /** Modifiers a binding may carry, in the order they must be written. */
    val MODIFIERS = listOf("Mod", "Ctrl", "Alt", "Shift", "Meta")

    /** Keys with a name rather than a character. */
    val NAMED_KEYS = setOf(
        "Enter", "Escape", "Tab", "Backspace", "Delete", "Space", "Home", "End",
        "PageUp", "PageDown", "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown",
    )

    /**
     * Reads every Tier 0 file [manifest] names, under [root]. Throws an
     * [ExtensionFailure] naming the file and what is wrong with it; the
     * caller is holding a staging folder, so a throw costs nothing.
     *
     * Returns what it read, so the installer could record it and a test can
     * look at it.
     */
    fun check(root: File, manifest: ExtensionManifest): Content {
        val contributes = manifest.contributes
        val themes = contributes.themes.map { theme ->
            ExtensionTheme.parse(read(root, theme.path, MAX_THEME_BYTES), theme.path, theme.dark)
        }
        duplicates(contributes.themes.map { it.id }) { "two themes have the id \"$it\"" }

        val languages = contributes.languages.map { language ->
            if (language.id in LANGUAGES) {
                throw refuse("the language \"${language.id}\" is one the editor already has")
            }
            val spec = LanguageSpec.parse(read(root, language.path, MAX_LANGUAGE_BYTES), language.path)
            if (spec.name != language.id) {
                throw refuse("${language.path} calls itself \"${spec.name}\" and the manifest calls it \"${language.id}\"")
            }
            spec
        }
        duplicates(contributes.languages.map { it.id }) { "two languages have the id \"$it\"" }
        duplicates(contributes.languages.flatMap { it.extensions }) { "two languages claim \"$it\"" }

        val known = LANGUAGES + contributes.languages.map { it.id }
        val snippets = contributes.snippets.map { snippet ->
            if (snippet.language !in known) {
                throw refuse(
                    "snippets for \"${snippet.language}\", which is neither a language this app has " +
                        "nor one this extension contributes",
                )
            }
            SnippetFile.parse(read(root, snippet.path, MAX_SNIPPETS_BYTES), snippet.path)
        }

        val keymaps = contributes.keymaps.map { keymap ->
            KeymapFile.parse(read(root, keymap.path, MAX_KEYMAP_BYTES), keymap.path)
        }
        duplicates(contributes.keymaps.map { it.id }) { "two keymaps have the id \"$it\"" }

        val icons = contributes.fileIcons.map { set ->
            val parsed = IconSetFile.parse(read(root, set.path, MAX_ICONS_BYTES), set.path)
            for (asset in parsed.assets()) {
                val file = File(root, asset)
                if (!file.isFile) {
                    throw refuse("${set.path} names the icon $asset, which the package does not carry")
                }
                if (file.length() > MAX_ICON_ASSET_BYTES) {
                    throw ExtensionFailure(
                        ExtensionProblem.TOO_LARGE,
                        "the icon $asset is ${file.length()} bytes, and $MAX_ICON_ASSET_BYTES is the most",
                    )
                }
                if (!isPng(file)) {
                    throw refuse("the icon $asset is not a PNG")
                }
            }
            parsed
        }
        duplicates(contributes.fileIcons.map { it.id }) { "two file-icon sets have the id \"$it\"" }

        return Content(themes, snippets, keymaps, icons, languages)
    }

    /** Everything a package's Tier 0 files turned out to hold. */
    data class Content(
        val themes: List<ExtensionTheme>,
        val snippets: List<SnippetFile>,
        val keymaps: List<KeymapFile>,
        val icons: List<IconSetFile>,
        val languages: List<LanguageSpec>,
    ) {
        val isEmpty: Boolean
            get() = themes.isEmpty() && snippets.isEmpty() && keymaps.isEmpty() &&
                icons.isEmpty() && languages.isEmpty()
    }

    private fun read(root: File, path: String, limit: Int): String {
        val file = File(root, path)
        if (!file.isFile) {
            throw ExtensionFailure(ExtensionProblem.MALFORMED, "the package does not carry $path")
        }
        if (file.length() > limit) {
            throw ExtensionFailure(
                ExtensionProblem.TOO_LARGE,
                "$path is ${file.length()} bytes, and $limit is the most for this kind of file",
            )
        }
        val bytes = try {
            file.readBytes()
        } catch (unreadable: IOException) {
            throw ExtensionFailure(ExtensionProblem.UNREADABLE, "$path could not be read", unreadable)
        }
        val text = String(bytes, Charsets.UTF_8)
        if (text.toByteArray(Charsets.UTF_8).size != bytes.size) {
            throw ExtensionFailure(ExtensionProblem.MALFORMED, "$path is not UTF-8")
        }
        return text
    }

    private fun isPng(file: File): Boolean {
        val head = ByteArray(PNG.size)
        file.inputStream().use { stream ->
            var filled = 0
            while (filled < head.size) {
                val read = stream.read(head, filled, head.size - filled)
                if (read < 0) return false
                filled += read
            }
        }
        return head.contentEquals(PNG)
    }

    private fun duplicates(values: List<String>, complaint: (String) -> String) {
        val seen = HashSet<String>()
        for (value in values) {
            if (!seen.add(value)) throw refuse(complaint(value))
        }
    }

    internal fun refuse(message: String, cause: Throwable? = null): ExtensionFailure =
        ExtensionFailure(ExtensionProblem.MALFORMED, message, cause)
}

/** One completion a snippet file contributes. */
data class Snippet(
    val prefix: String,
    val label: String,
    val description: String?,
    /** The body's lines, as written; `\n` between them is implied. */
    val body: List<String>,
    /** The `${name}` fields, in the order the editor will visit them. */
    val fields: List<String>,
)

/**
 * Snippets for one language (EXTENSION_API §4.1).
 *
 * The body's only syntax is the editor's own: `${name}` is a field, `${}` is
 * an unnamed one, and `\$` is a dollar. TextMate's numbered `${1:name}` is
 * *not* read — CodeMirror visits fields in the order they are written, so a
 * file that numbered them would be visited in an order it did not ask for.
 * A numbered field is refused with that explanation rather than silently
 * reinterpreted.
 */
data class SnippetFile(val snippets: List<Snippet>) {
    companion object {
        const val SCHEMA = 1L
        const val MAX_SNIPPETS = 200
        const val MAX_PREFIX = 32
        const val MAX_LABEL = 60
        const val MAX_DESCRIPTION = 200
        const val MAX_LINES = 64
        const val MAX_LINE = 200
        const val MAX_FIELDS = 12

        private val PREFIX = Regex("^[A-Za-z_][A-Za-z0-9_.+-]*$")
        private val FIELD = Regex("^[A-Za-z_][A-Za-z0-9_ -]*$")
        private val TOP = setOf("schema", "snippets")
        private val ENTRY = setOf("prefix", "label", "description", "body")

        fun parse(text: String, where: String): SnippetFile {
            val root = Tier0Json.document(text, where)
            Tier0Json.schema(root, where, SCHEMA)
            Tier0Json.unknown(root, TOP, where)
            val entries = Tier0Json.objects(root, "snippets", where, MAX_SNIPPETS)
            if (entries.isEmpty()) throw Tier0.refuse("$where contributes no snippets")

            val prefixes = HashSet<String>()
            val snippets = entries.map { entry ->
                Tier0Json.unknown(entry, ENTRY, "a snippet of $where")
                val prefix = Tier0Json.text(entry, "prefix", where, MAX_PREFIX)
                if (!PREFIX.matches(prefix)) {
                    throw Tier0.refuse("$where: \"$prefix\" is not a prefix a user could type")
                }
                if (!prefixes.add(prefix)) {
                    throw Tier0.refuse("$where has the prefix \"$prefix\" twice")
                }
                val body = Tier0Json.strings(entry, "body", where, MAX_LINES)
                if (body.isEmpty()) throw Tier0.refuse("$where: the snippet \"$prefix\" has an empty body")
                for (line in body) {
                    if (line.length > MAX_LINE) {
                        throw Tier0.refuse("$where: a line of \"$prefix\" is longer than $MAX_LINE characters")
                    }
                    if (line.any { it.isISOControl() && it != '\t' }) {
                        throw Tier0.refuse("$where: a line of \"$prefix\" holds a control character")
                    }
                }
                Snippet(
                    prefix = prefix,
                    label = Tier0Json.text(entry, "label", where, MAX_LABEL),
                    description = entry["description"]?.let {
                        Tier0Json.text(entry, "description", where, MAX_DESCRIPTION)
                    },
                    body = body,
                    fields = fields(body.joinToString("\n"), prefix, where),
                )
            }
            return SnippetFile(snippets)
        }

        /** The `${name}` fields of [body], in order, with every other dollar refused. */
        fun fields(body: String, prefix: String, where: String): List<String> {
            val found = ArrayList<String>()
            var at = 0
            while (at < body.length) {
                val dollar = body.indexOf('$', at)
                if (dollar < 0) break
                if (dollar > 0 && body[dollar - 1] == '\\') {
                    at = dollar + 1
                    continue
                }
                if (dollar + 1 >= body.length || body[dollar + 1] != '{') {
                    throw Tier0.refuse(
                        "$where: \"$prefix\" has a \$ that is not a field; write \\\$ for a dollar",
                    )
                }
                val close = body.indexOf('}', dollar + 2)
                if (close < 0) throw Tier0.refuse("$where: \"$prefix\" has a field that is never closed")
                val name = body.substring(dollar + 2, close)
                if (name.isNotEmpty() && !FIELD.matches(name)) {
                    throw Tier0.refuse(
                        "$where: \"$prefix\" has the field \"\${$name}\"; fields are named, not numbered, " +
                            "and the editor visits them in the order they are written",
                    )
                }
                found += name
                at = close + 1
            }
            if (found.size > MAX_FIELDS) {
                throw Tier0.refuse("$where: \"$prefix\" has ${found.size} fields, and $MAX_FIELDS is the most")
            }
            return found
        }
    }
}

/** One key bound to one command. */
data class KeyBinding(val key: String, val command: String)

/**
 * A keymap: other keys for commands the app already has (EXTENSION_API §4.1).
 *
 * A keymap adds no behaviour. It may only name a command in [Tier0.COMMANDS],
 * so the worst a keymap can do is move something the user could already do.
 * What it may not do is take a key the system owns ([Tier0.RESERVED]).
 */
data class KeymapFile(val bindings: List<KeyBinding>) {
    companion object {
        const val SCHEMA = 1L
        const val MAX_BINDINGS = 128

        private val TOP = setOf("schema", "bindings")
        private val ENTRY = setOf("key", "command")
        private val CHARACTER = Regex("^[a-z0-9`\\-=\\[\\]\\\\;',./]$")
        private val FUNCTION = Regex("^F([1-9]|1[0-2])$")

        fun parse(text: String, where: String): KeymapFile {
            val root = Tier0Json.document(text, where)
            Tier0Json.schema(root, where, SCHEMA)
            Tier0Json.unknown(root, TOP, where)
            val entries = Tier0Json.objects(root, "bindings", where, MAX_BINDINGS)
            if (entries.isEmpty()) throw Tier0.refuse("$where binds nothing")

            val keys = HashSet<String>()
            val bindings = entries.map { entry ->
                Tier0Json.unknown(entry, ENTRY, "a binding of $where")
                val key = Tier0Json.text(entry, "key", where, 40)
                check(key, where)
                if (!keys.add(key)) throw Tier0.refuse("$where binds $key twice")
                val command = Tier0Json.text(entry, "command", where, 40)
                if (command in Tier0.UNBINDABLE) {
                    throw Tier0.refuse("$where binds $key to $command, which is the host's and not a key")
                }
                if (command !in Tier0.COMMANDS) {
                    throw Tier0.refuse("$where binds $key to \"$command\", which is not a command this app has")
                }
                KeyBinding(key, command)
            }
            return KeymapFile(bindings)
        }

        /**
         * `Mod-Shift-p`, `Ctrl-Alt-ArrowUp`, `F5`: modifiers in the order of
         * [Tier0.MODIFIERS], each at most once, then one key.
         */
        fun check(key: String, where: String) {
            if (key in Tier0.RESERVED) {
                throw Tier0.refuse("$where binds $key, which the system owns")
            }
            val parts = key.split('-')
            // A key can be the `-` character itself, which splitting eats.
            val base = if (key.endsWith("--")) "-" else parts.last()
            val modifiers = if (key.endsWith("--")) parts.dropLast(2) else parts.dropLast(1)
            var order = -1
            val seen = HashSet<String>()
            for (modifier in modifiers) {
                val index = Tier0.MODIFIERS.indexOf(modifier)
                if (index < 0) throw Tier0.refuse("$where: \"$modifier\" of $key is not a modifier")
                if (!seen.add(modifier)) throw Tier0.refuse("$where: $key names $modifier twice")
                if (index <= order) {
                    throw Tier0.refuse(
                        "$where: the modifiers of $key are out of order; they are written " +
                            Tier0.MODIFIERS.joinToString("-") + "-key",
                    )
                }
                order = index
            }
            if ("Mod" in seen && "Ctrl" in seen) {
                throw Tier0.refuse("$where: $key names both Mod and Ctrl, and Mod is Ctrl here")
            }
            val isKey = base in Tier0.NAMED_KEYS || FUNCTION.matches(base) || CHARACTER.matches(base)
            if (!isKey) {
                throw Tier0.refuse("$where: \"$base\" of $key is not a key; letters are written in lower case")
            }
            val bare = seen.isEmpty() || seen == setOf("Shift")
            if (bare && !FUNCTION.matches(base)) {
                throw Tier0.refuse("$where: $key needs a modifier, or it would fire while typing")
            }
        }
    }
}

/**
 * A file-icon set: a small table of icons, and the names and extensions that
 * take them (EXTENSION_API §4.1).
 *
 * The table is indirect on purpose — `icons` says what an icon *is* once, and
 * `names` and `extensions` point at it — so a set that dresses forty
 * extensions in one glyph says the glyph once and cannot disagree with
 * itself about it.
 */
data class IconSetFile(
    /** An icon's local name → either a glyph of [Tier0.GLYPHS] or a carried asset. */
    val icons: Map<String, Icon>,
    /** A whole file name, lower case → an icon's local name. */
    val names: Map<String, String>,
    /** A file extension without its dot, lower case → an icon's local name. */
    val extensions: Map<String, String>,
) {
    /** One icon: the app's own glyph, or a PNG the package carries. */
    data class Icon(val glyph: String?, val asset: String?)

    /** Every asset this set names, for the caller to find and measure. */
    fun assets(): List<String> = icons.values.mapNotNull { it.asset }

    companion object {
        const val SCHEMA = 1L
        const val MAX_ICONS = 64
        const val MAX_RULES = 256

        private val TOP = setOf("schema", "icons", "names", "extensions")
        private val ICON = setOf("glyph", "asset")
        private val LOCAL = Regex("^[a-z][a-z0-9-]*$")
        private val EXTENSION = Regex("^[a-z0-9][a-z0-9.+-]*$")
        private val FILE_NAME = Regex("^[^/\\\\]{1,64}$")

        fun parse(text: String, where: String): IconSetFile {
            val root = Tier0Json.document(text, where)
            Tier0Json.schema(root, where, SCHEMA)
            Tier0Json.unknown(root, TOP, where)

            val table = root["icons"] as? Map<*, *> ?: throw Tier0.refuse("$where has no icons object")
            if (table.isEmpty()) throw Tier0.refuse("$where defines no icons")
            if (table.size > MAX_ICONS) {
                throw ExtensionFailure(
                    ExtensionProblem.TOO_LARGE,
                    "$where defines ${table.size} icons, and $MAX_ICONS is the most",
                )
            }
            val icons = LinkedHashMap<String, Icon>(table.size)
            for ((rawName, rawIcon) in table) {
                val name = rawName as? String ?: throw Tier0.refuse("$where has an icon whose name is not a name")
                if (!LOCAL.matches(name)) throw Tier0.refuse("$where: \"$name\" is not an icon name")
                val icon = rawIcon as? Map<*, *> ?: throw Tier0.refuse("$where: the icon \"$name\" is not an object")
                Tier0Json.unknown(icon, ICON, "the icon \"$name\" of $where")
                val glyph = icon["glyph"] as? String
                val asset = icon["asset"] as? String
                if ((glyph == null) == (asset == null)) {
                    throw Tier0.refuse("$where: the icon \"$name\" is one glyph or one asset, not both and not neither")
                }
                if (glyph != null && glyph !in Tier0.GLYPHS) {
                    throw Tier0.refuse("$where: \"$glyph\" is not a glyph this app draws")
                }
                if (asset != null) {
                    relative(asset, "$where: the icon \"$name\"")
                    if (!asset.endsWith(".png")) {
                        throw Tier0.refuse("$where: the icon \"$name\" is $asset, and an icon asset is a .png")
                    }
                }
                icons[name] = Icon(glyph = glyph, asset = asset)
            }

            val names = rules(root, "names", where, icons.keys) { key ->
                if (!FILE_NAME.matches(key)) throw Tier0.refuse("$where: \"$key\" is not a file name")
                key.lowercase()
            }
            val extensions = rules(root, "extensions", where, icons.keys) { key ->
                if (!EXTENSION.matches(key)) {
                    throw Tier0.refuse("$where: \"$key\" is not a file extension; write it without its dot")
                }
                key
            }
            if (names.isEmpty() && extensions.isEmpty()) {
                throw Tier0.refuse("$where maps no name and no extension onto an icon")
            }
            for (name in icons.keys) {
                if (name !in names.values && name !in extensions.values) {
                    throw Tier0.refuse("$where: the icon \"$name\" is never used")
                }
            }
            return IconSetFile(icons = icons, names = names, extensions = extensions)
        }

        private fun rules(
            root: Map<*, *>,
            key: String,
            where: String,
            icons: Set<String>,
            name: (String) -> String,
        ): Map<String, String> {
            val value = root[key] ?: return emptyMap()
            val map = value as? Map<*, *> ?: throw Tier0.refuse("$where: $key is not an object")
            if (map.size > MAX_RULES) {
                throw ExtensionFailure(
                    ExtensionProblem.TOO_LARGE,
                    "$where: $key has ${map.size} entries, and $MAX_RULES is the most",
                )
            }
            val out = LinkedHashMap<String, String>(map.size)
            for ((rawKey, rawIcon) in map) {
                val text = rawKey as? String ?: throw Tier0.refuse("$where: $key has a key that is not text")
                val icon = rawIcon as? String ?: throw Tier0.refuse("$where: $key.$text does not name an icon")
                if (icon !in icons) throw Tier0.refuse("$where: $key.$text names the icon \"$icon\", which is not defined")
                val normalised = name(text)
                if (out.put(normalised, icon) != null) {
                    throw Tier0.refuse("$where: $key has \"$normalised\" twice")
                }
            }
            return out
        }

        private fun relative(path: String, where: String) {
            val plain = path.isNotEmpty() && !path.startsWith("/") && !path.contains('\\') &&
                !path.contains("//") && path.split('/').none { it.isEmpty() || it == "." || it == ".." }
            if (!plain) throw ExtensionFailure(ExtensionProblem.UNSAFE, "$where is not a plain relative path: \"$path\"")
        }
    }
}

/**
 * A simple language: what makes a token, written as lists of literal words
 * and literal delimiters (EXTENSION_API §4.1).
 *
 * The page compiles this into a CodeMirror `StreamLanguage`. Nothing here is
 * a pattern and nothing here is code, which is the whole point: a language
 * definition can be read by a reviewer in a minute and cannot spend a frame.
 * The price is that it cannot describe a language whose tokens need context
 * — a here-document, a nested template — and such a language wants a real
 * grammar, which Tier 0 does not have.
 */
data class LanguageSpec(
    val name: String,
    val caseInsensitive: Boolean,
    val lineComment: String?,
    val blockComment: Pair<String, String>?,
    val keywords: List<String>,
    val types: List<String>,
    val constants: List<String>,
    val operators: List<String>,
    val strings: List<StringRule>,
    val numbers: Boolean,
    val identifiers: Boolean,
    val brackets: List<String>,
    val indentUnit: Int,
    val indentIncrease: List<String>,
    val indentDecrease: List<String>,
) {
    /** One kind of string literal. */
    data class StringRule(val start: String, val end: String, val escape: String?, val multiline: Boolean)

    companion object {
        const val SCHEMA = 1L
        const val MAX_WORDS = 512
        const val MAX_WORD = 40
        const val MAX_STRINGS = 8
        const val MAX_BRACKETS = 8
        const val MAX_DELIMITER = 4

        private val TOP = setOf(
            "schema", "name", "caseInsensitive", "lineComment", "blockComment",
            "keywords", "types", "constants", "operators", "strings", "numbers",
            "identifiers", "brackets", "indent",
        )
        private val STRING_RULE = setOf("start", "end", "escape", "multiline")
        private val INDENT = setOf("unit", "increase", "decrease")
        private val NAME = Regex("^[a-z][a-z0-9+#.-]*$")
        private val WORD = Regex("^\\S+$")

        fun parse(text: String, where: String): LanguageSpec {
            val root = Tier0Json.document(text, where)
            Tier0Json.schema(root, where, SCHEMA)
            Tier0Json.unknown(root, TOP, where)

            val name = Tier0Json.text(root, "name", where, 40)
            if (!NAME.matches(name)) throw Tier0.refuse("$where: \"$name\" is not a language id")

            val keywords = words(root, "keywords", where)
            val types = words(root, "types", where)
            val constants = words(root, "constants", where)
            val operators = delimiters(root, "operators", where, MAX_WORDS)
            val strings = Tier0Json.objects(root, "strings", where, MAX_STRINGS).map { rule ->
                Tier0Json.unknown(rule, STRING_RULE, "a string rule of $where")
                StringRule(
                    start = delimiter(Tier0Json.text(rule, "start", where, MAX_DELIMITER), where),
                    end = delimiter(Tier0Json.text(rule, "end", where, MAX_DELIMITER), where),
                    escape = (rule["escape"] as? String)?.let { delimiter(it, where) },
                    multiline = rule["multiline"] as? Boolean ?: false,
                )
            }
            val brackets = delimiters(root, "brackets", where, MAX_BRACKETS).map { pair ->
                if (pair.length != 2) throw Tier0.refuse("$where: \"$pair\" is not a bracket pair, as ()")
                pair
            }

            val indent = root["indent"] as? Map<*, *>
            var unit = 2
            var increase = emptyList<String>()
            var decrease = emptyList<String>()
            if (indent != null) {
                Tier0Json.unknown(indent, INDENT, "the indent of $where")
                unit = (indent["unit"] as? Long)?.toInt() ?: 2
                if (unit < 1 || unit > 8) throw Tier0.refuse("$where: an indent unit is 1 to 8 spaces, not $unit")
                increase = delimiters(indent, "increase", where, MAX_BRACKETS)
                decrease = delimiters(indent, "decrease", where, MAX_BRACKETS)
            }

            val spec = LanguageSpec(
                name = name,
                caseInsensitive = root["caseInsensitive"] as? Boolean ?: false,
                lineComment = (root["lineComment"] as? String)?.let { delimiter(it, where) },
                blockComment = blockComment(root, where),
                keywords = keywords,
                types = types,
                constants = constants,
                operators = operators,
                strings = strings,
                numbers = root["numbers"] as? Boolean ?: true,
                identifiers = root["identifiers"] as? Boolean ?: true,
                brackets = brackets,
                indentUnit = unit,
                indentIncrease = increase,
                indentDecrease = decrease,
            )
            if (spec.isSilent) {
                throw Tier0.refuse("$where colours nothing: it has no keywords, strings, comments or numbers")
            }
            return spec
        }

        private fun blockComment(root: Map<*, *>, where: String): Pair<String, String>? {
            val value = root["blockComment"] ?: return null
            val list = value as? List<*> ?: throw Tier0.refuse("$where: blockComment is [open, close]")
            if (list.size != 2) throw Tier0.refuse("$where: blockComment is [open, close]")
            val open = list[0] as? String ?: throw Tier0.refuse("$where: blockComment's opening is not text")
            val close = list[1] as? String ?: throw Tier0.refuse("$where: blockComment's closing is not text")
            return delimiter(open, where) to delimiter(close, where)
        }

        private fun words(root: Map<*, *>, key: String, where: String): List<String> {
            val list = Tier0Json.strings(root, key, where, MAX_WORDS)
            val seen = HashSet<String>()
            for (word in list) {
                if (word.length > MAX_WORD || !WORD.matches(word)) {
                    throw Tier0.refuse("$where: \"$word\" of $key is not one word")
                }
                if (!seen.add(word)) throw Tier0.refuse("$where: $key holds \"$word\" twice")
            }
            return list
        }

        private fun delimiters(root: Map<*, *>, key: String, where: String, limit: Int): List<String> =
            Tier0Json.strings(root, key, where, limit).map { delimiter(it, where) }

        private fun delimiter(value: String, where: String): String {
            if (value.isEmpty() || value.length > MAX_DELIMITER) {
                throw Tier0.refuse("$where: \"$value\" is not a delimiter of 1 to $MAX_DELIMITER characters")
            }
            if (value.any { it.isISOControl() || it == ' ' }) {
                throw Tier0.refuse("$where: a delimiter holds a space or a control character")
            }
            return value
        }
    }

    /** True when the specification would colour nothing at all. */
    val isSilent: Boolean
        get() = keywords.isEmpty() && types.isEmpty() && constants.isEmpty() &&
            strings.isEmpty() && lineComment == null && blockComment == null && !numbers
}

/** The reading a Tier 0 file needs, in the voice the rest of this file speaks. */
internal object Tier0Json {
    fun document(text: String, where: String): Map<*, *> {
        val parsed = try {
            MiniJson.parse(text)
        } catch (notJson: IllegalArgumentException) {
            throw Tier0.refuse("$where is not JSON: ${notJson.message}", notJson)
        }
        return parsed as? Map<*, *> ?: throw Tier0.refuse("$where is not an object")
    }

    fun schema(root: Map<*, *>, where: String, expected: Long) {
        val schema = root["schema"] as? Long ?: throw Tier0.refuse("$where does not say which schema it is")
        if (schema != expected) {
            throw ExtensionFailure(
                ExtensionProblem.INCOMPATIBLE,
                "$where is schema $schema; this app reads $expected",
            )
        }
    }

    fun unknown(map: Map<*, *>, allowed: Set<String>, where: String) {
        for (key in map.keys) {
            val name = key as? String ?: throw Tier0.refuse("$where has a key that is not a name")
            if (name !in allowed) throw Tier0.refuse("$where has a field this version does not know: $name")
        }
    }

    fun text(map: Map<*, *>, key: String, where: String, limit: Int): String {
        val value = map[key] as? String ?: throw Tier0.refuse("$where: $key is missing, or is not text")
        if (value.isEmpty() || value.length > limit) {
            throw Tier0.refuse("$where: $key is empty or longer than $limit characters")
        }
        if (value.any { it.isISOControl() }) throw Tier0.refuse("$where: $key holds a control character")
        return value
    }

    fun strings(map: Map<*, *>, key: String, where: String, limit: Int): List<String> {
        val value = map[key] ?: return emptyList()
        val list = value as? List<*> ?: throw Tier0.refuse("$where: $key is not a list")
        if (list.size > limit) {
            throw ExtensionFailure(
                ExtensionProblem.TOO_LARGE,
                "$where: $key has ${list.size} entries, and $limit is the most",
            )
        }
        return list.map { it as? String ?: throw Tier0.refuse("$where: an entry of $key is not text") }
    }

    fun objects(map: Map<*, *>, key: String, where: String, limit: Int): List<Map<*, *>> {
        val value = map[key] ?: return emptyList()
        val list = value as? List<*> ?: throw Tier0.refuse("$where: $key is not a list")
        if (list.size > limit) {
            throw ExtensionFailure(
                ExtensionProblem.TOO_LARGE,
                "$where: $key has ${list.size} entries, and $limit is the most",
            )
        }
        return list.map { it as? Map<*, *> ?: throw Tier0.refuse("$where: an entry of $key is not an object") }
    }
}
