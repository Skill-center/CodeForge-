package dev.codeforge.app.extensions

import dev.codeforge.app.search.MiniJson

/** Why an extension cannot be installed or used. Each code travels to Dart. */
enum class ExtensionProblem(val code: String) {
    /** Not a zip, truncated, or an entry that could not be read. */
    UNREADABLE("unreadable"),

    /** No `extension.json`, not JSON, a field that is not what it must be, or a field we do not know. */
    MALFORMED("malformed"),

    /** A name that is not a plain relative path, a name twice, or a path that would leave the folder. */
    UNSAFE("unsafe"),

    /** Past a cap: entries, one file's size, everything's size, or a compression ratio. */
    TOO_LARGE("too_large"),

    /** Another `api` version, or an `engines.codeforge` this build does not satisfy. */
    INCOMPATIBLE("incompatible"),

    /** The device could not store it: no space, or a write failed. */
    STORAGE("storage"),

    /** Asked about an extension that is not installed. */
    NOT_INSTALLED("not_installed"),
}

/** A typed refusal. Nothing is left behind when one is thrown. */
class ExtensionFailure(
    val problem: ExtensionProblem,
    message: String,
    cause: Throwable? = null,
) : Exception(message, cause)

/** A command an extension contributes: it goes into the app's own registry, and so into the palette. */
data class CommandContribution(val id: String, val title: String, val category: String?)

/** Snippets for one language, in a file the package carries. */
data class SnippetContribution(val language: String, val path: String)

/** A theme: a full colour set in a file the package carries, light or dark. */
data class ThemeContribution(val id: String, val label: String, val dark: Boolean, val path: String)

/** A language definition: tokens, comments and brackets, with the names and extensions it claims. */
data class LanguageContribution(val id: String, val label: String, val path: String, val extensions: List<String>)

/** A file-icon set: names and extensions mapped onto glyphs or assets. */
data class FileIconContribution(val id: String, val label: String, val path: String)

/** A keymap preset: other keys for commands the app already has. */
data class KeymapContribution(val id: String, val label: String, val path: String)

/** A view an extension draws in the panel it names. Tier 1. */
data class ViewContribution(val id: String, val title: String, val panel: String)

/** Everything an extension contributes. Empty lists are the normal case. */
data class ExtensionContributions(
    val themes: List<ThemeContribution> = emptyList(),
    val snippets: List<SnippetContribution> = emptyList(),
    val commands: List<CommandContribution> = emptyList(),
    val languages: List<LanguageContribution> = emptyList(),
    val fileIcons: List<FileIconContribution> = emptyList(),
    val keymaps: List<KeymapContribution> = emptyList(),
    val views: List<ViewContribution> = emptyList(),
) {
    val isEmpty: Boolean
        get() = themes.isEmpty() && snippets.isEmpty() && commands.isEmpty() &&
            languages.isEmpty() && fileIcons.isEmpty() && keymaps.isEmpty() && views.isEmpty()

    /** True when something here needs code to run: a host process, and `main` (ADR-0017). */
    val needsHost: Boolean get() = commands.isNotEmpty() || views.isNotEmpty()

    /** Every path the package must carry for these contributions. */
    fun paths(): List<String> =
        themes.map { it.path } + snippets.map { it.path } + languages.map { it.path } +
            fileIcons.map { it.path } + keymaps.map { it.path }
}

/**
 * An extension's `extension.json`, parsed and checked (Phase 8 W2;
 * docs/EXTENSION_API.md §3). The rules are the document's, and two of them
 * are worth saying out loud:
 *
 *   * **A field we do not know is a refusal, not something to ignore.** A
 *     package built for a later API must not half-install: its unknown keys
 *     would be exactly the part that matters.
 *   * **The permissions are a closed set** ([PERMISSIONS], EXTENSION_API §9).
 *     `terminal.spawn` and `network` are not in v1's vocabulary, so a package
 *     asking for one is refused here and not silently stripped.
 *
 * What this class does *not* check is what it cannot know on its own: that a
 * language id is one the editor has, or that a contributed file is really
 * there. The package reader checks the files ([ExtensionPackage]), and Dart
 * checks the ids against the editor's list when it loads the extension.
 */
data class ExtensionManifest(
    val id: String,
    val version: String,
    val api: String,
    val displayName: String,
    val description: String,
    val publisher: String,
    /** `engines.codeforge`, as written: `>=0.8`. */
    val engines: String,
    /** The one JavaScript file the host runs; null for Tier 0. */
    val main: String?,
    val contributes: ExtensionContributions,
    val permissions: List<String>,
    val activationEvents: List<String>,
) {
    /** 0 when nothing here runs code, 1 when something does (ADR-0017). */
    val tier: Int get() = if (contributes.needsHost) 1 else 0

    companion object {
        /** The one API version this build speaks. */
        const val API = "1"

        /** What an extension may ask for in v1. Nothing else exists (EXTENSION_API §5). */
        val PERMISSIONS = setOf("workspace.read", "workspace.write", "editor.write")

        const val MANIFEST = "extension.json"

        private val ID = Regex("^[a-z][a-z0-9]*(\\.[a-z0-9][a-z0-9-]*)+$")
        private val VERSION = Regex("^(0|[1-9]\\d*)\\.(0|[1-9]\\d*)\\.(0|[1-9]\\d*)(-[0-9A-Za-z.-]+)?$")
        private val PUBLISHER = Regex("^[a-z][a-z0-9-]*$")
        private val NAME = Regex("^[a-z][a-z0-9+#.-]*$")
        private val COMMAND = Regex("^[a-z][A-Za-z0-9]*(\\.[A-Za-z0-9]+)+$")
        private val ENGINES = Regex("^>=(0|[1-9]\\d*)\\.(0|[1-9]\\d*)(\\.(0|[1-9]\\d*))?$")
        private val EXTENSION = Regex("^\\.[A-Za-z0-9][A-Za-z0-9.+-]*$")

        private val TOP = setOf(
            "id", "version", "api", "displayName", "description", "publisher",
            "engines", "main", "contributes", "permissions", "activationEvents",
        )
        private val CONTRIBUTIONS = setOf("themes", "snippets", "commands", "languages", "fileIcons", "keymaps", "views")

        private const val MAX_DISPLAY_NAME = 60
        private const val MAX_DESCRIPTION = 200
        private const val MAX_LIST = 64

        /**
         * [text] as a manifest, or an [ExtensionFailure]. [codeforgeVersion]
         * is this build's version, which `engines.codeforge` must accept.
         */
        fun parse(text: String, codeforgeVersion: String): ExtensionManifest {
            val document = try {
                MiniJson.parse(text)
            } catch (notJson: IllegalArgumentException) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "$MANIFEST is not JSON: ${notJson.message}", notJson)
            }
            val root = document as? Map<*, *>
                ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "$MANIFEST is not an object")
            unknown(root, TOP, MANIFEST)

            val api = string(root, "api")
            if (api != API) {
                throw ExtensionFailure(
                    ExtensionProblem.INCOMPATIBLE,
                    "this extension speaks API $api; this app speaks $API",
                )
            }
            val id = string(root, "id")
            if (!ID.matches(id) || id.length > 64) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "\"$id\" is not an id: it is reverse-DNS, as com.example.thing")
            }
            val publisher = string(root, "publisher")
            if (!PUBLISHER.matches(publisher)) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "\"$publisher\" is not a publisher")
            }
            if (!id.startsWith("$publisher.")) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "the id $id does not begin with the publisher $publisher")
            }
            val version = string(root, "version")
            if (!VERSION.matches(version)) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "\"$version\" is not a version: it is SemVer, as 1.0.0")
            }
            val displayName = text(root, "displayName", MAX_DISPLAY_NAME)
            val description = text(root, "description", MAX_DESCRIPTION)

            val engines = (root["engines"] as? Map<*, *>)
                ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "no engines")
            unknown(engines, setOf("codeforge"), "engines")
            val wanted = string(engines, "codeforge")
            if (!ENGINES.matches(wanted)) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "engines.codeforge is \">=0.1\", not \"$wanted\"")
            }
            if (!satisfies(wanted, codeforgeVersion)) {
                throw ExtensionFailure(
                    ExtensionProblem.INCOMPATIBLE,
                    "this extension needs CodeForge $wanted, and this is $codeforgeVersion",
                )
            }

            val contributes = contributions(root)
            if (contributes.isEmpty) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "this extension contributes nothing")
            }
            val main = root["main"]?.let { value ->
                val path = value as? String
                    ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "main is not a path")
                relative(path, "main")
                path
            }
            if (contributes.needsHost && main == null) {
                throw ExtensionFailure(
                    ExtensionProblem.MALFORMED,
                    "this extension contributes commands or a view, which need code, and names no main",
                )
            }
            if (!contributes.needsHost && main != null) {
                throw ExtensionFailure(
                    ExtensionProblem.MALFORMED,
                    "this extension names main and contributes nothing that runs code",
                )
            }

            val permissions = strings(root, "permissions")
            for (permission in permissions) {
                if (permission !in PERMISSIONS) {
                    throw ExtensionFailure(
                        ExtensionProblem.MALFORMED,
                        "\"$permission\" is not a permission this version has: ${PERMISSIONS.sorted().joinToString(", ")}",
                    )
                }
            }
            if (permissions.toSet().size != permissions.size) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "a permission is asked for twice")
            }

            val events = strings(root, "activationEvents")
            val commandIds = contributes.commands.map { it.id }.toSet()
            for (event in events) {
                when {
                    event == "onStartupFinished" -> Unit
                    event.startsWith("onCommand:") -> {
                        val command = event.removePrefix("onCommand:")
                        if (command !in commandIds) {
                            throw ExtensionFailure(ExtensionProblem.MALFORMED, "$event names a command this extension does not contribute")
                        }
                    }
                    event.startsWith("onLanguage:") -> {
                        val language = event.removePrefix("onLanguage:")
                        if (!NAME.matches(language)) {
                            throw ExtensionFailure(ExtensionProblem.MALFORMED, "$event does not name a language")
                        }
                    }
                    else -> throw ExtensionFailure(
                        ExtensionProblem.MALFORMED,
                        "\"$event\" is not an activation event: onStartupFinished, onCommand:<id> or onLanguage:<id>",
                    )
                }
            }
            if (contributes.needsHost && events.isEmpty()) {
                throw ExtensionFailure(
                    ExtensionProblem.MALFORMED,
                    "this extension runs code and names no activationEvents, so it could never start",
                )
            }

            return ExtensionManifest(
                id = id,
                version = version,
                api = api,
                displayName = displayName,
                description = description,
                publisher = publisher,
                engines = wanted,
                main = main,
                contributes = contributes,
                permissions = permissions,
                activationEvents = events,
            )
        }

        /** Whether [version] satisfies an `engines.codeforge` of the `>=x.y[.z]` form. */
        fun satisfies(engines: String, version: String): Boolean {
            val wanted = numbers(engines.removePrefix(">="))
            val have = numbers(version)
            for (index in 0 until maxOf(wanted.size, have.size)) {
                val a = have.getOrElse(index) { 0 }
                val b = wanted.getOrElse(index) { 0 }
                if (a != b) return a > b
            }
            return true
        }

        private fun numbers(version: String): List<Int> =
            version.substringBefore('-').split('.').map { it.toIntOrNull() ?: 0 }

        private fun contributions(root: Map<*, *>): ExtensionContributions {
            val contributes = root["contributes"]
                ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "no contributes")
            val map = contributes as? Map<*, *>
                ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "contributes is not an object")
            unknown(map, CONTRIBUTIONS, "contributes")
            return ExtensionContributions(
                themes = objects(map, "themes").map { theme ->
                    unknown(theme, setOf("id", "label", "dark", "path"), "a theme")
                    ThemeContribution(
                        id = name(theme, "id", "a theme"),
                        label = text(theme, "label", MAX_DISPLAY_NAME),
                        dark = theme["dark"] as? Boolean
                            ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "a theme does not say whether it is dark"),
                        path = relative(string(theme, "path"), "a theme's path"),
                    )
                },
                snippets = objects(map, "snippets").map { snippet ->
                    unknown(snippet, setOf("language", "path"), "a snippet file")
                    SnippetContribution(
                        language = name(snippet, "language", "a snippet file"),
                        path = relative(string(snippet, "path"), "a snippet file's path"),
                    )
                },
                commands = objects(map, "commands").map { command ->
                    unknown(command, setOf("id", "title", "category"), "a command")
                    val commandId = string(command, "id")
                    if (!COMMAND.matches(commandId)) {
                        throw ExtensionFailure(ExtensionProblem.MALFORMED, "\"$commandId\" is not a command id, as py.runFile")
                    }
                    CommandContribution(
                        id = commandId,
                        title = text(command, "title", MAX_DISPLAY_NAME),
                        category = (command["category"] as? String)?.also { category ->
                            if (category.length > MAX_DISPLAY_NAME) {
                                throw ExtensionFailure(ExtensionProblem.MALFORMED, "a command's category is too long")
                            }
                        },
                    )
                },
                languages = objects(map, "languages").map { language ->
                    unknown(language, setOf("id", "label", "path", "extensions"), "a language")
                    LanguageContribution(
                        id = name(language, "id", "a language"),
                        label = text(language, "label", MAX_DISPLAY_NAME),
                        path = relative(string(language, "path"), "a language's path"),
                        extensions = strings(language, "extensions").map { suffix ->
                            if (!EXTENSION.matches(suffix)) {
                                throw ExtensionFailure(ExtensionProblem.MALFORMED, "\"$suffix\" is not a file extension, as .py")
                            }
                            suffix
                        },
                    )
                },
                fileIcons = objects(map, "fileIcons").map { icons ->
                    unknown(icons, setOf("id", "label", "path"), "a file-icon set")
                    FileIconContribution(
                        id = name(icons, "id", "a file-icon set"),
                        label = text(icons, "label", MAX_DISPLAY_NAME),
                        path = relative(string(icons, "path"), "a file-icon set's path"),
                    )
                },
                keymaps = objects(map, "keymaps").map { keymap ->
                    unknown(keymap, setOf("id", "label", "path"), "a keymap")
                    KeymapContribution(
                        id = name(keymap, "id", "a keymap"),
                        label = text(keymap, "label", MAX_DISPLAY_NAME),
                        path = relative(string(keymap, "path"), "a keymap's path"),
                    )
                },
                views = objects(map, "views").map { view ->
                    unknown(view, setOf("id", "title", "panel"), "a view")
                    ViewContribution(
                        id = name(view, "id", "a view"),
                        title = text(view, "title", MAX_DISPLAY_NAME),
                        panel = name(view, "panel", "a view"),
                    )
                },
            )
        }

        /** Refuses a key we do not know: a manifest from a later API must not half-install. */
        private fun unknown(map: Map<*, *>, allowed: Set<String>, where: String) {
            for (key in map.keys) {
                val name = key as? String
                    ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "$where has a key that is not a name")
                if (name !in allowed) {
                    throw ExtensionFailure(ExtensionProblem.MALFORMED, "$where has a field this version does not know: $name")
                }
            }
        }

        private fun objects(map: Map<*, *>, key: String): List<Map<*, *>> {
            val value = map[key] ?: return emptyList()
            val list = value as? List<*>
                ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "contributes.$key is not a list")
            if (list.size > MAX_LIST) {
                throw ExtensionFailure(ExtensionProblem.TOO_LARGE, "contributes.$key has ${list.size} entries, and $MAX_LIST is the most")
            }
            return list.map { item ->
                item as? Map<*, *>
                    ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "an entry of contributes.$key is not an object")
            }
        }

        private fun string(map: Map<*, *>, key: String): String =
            map[key] as? String
                ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "$key is missing, or is not text")

        private fun name(map: Map<*, *>, key: String, where: String): String {
            val value = string(map, key)
            if (!NAME.matches(value)) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "$where: \"$value\" is not a name")
            }
            return value
        }

        private fun text(map: Map<*, *>, key: String, limit: Int): String {
            val value = string(map, key)
            if (value.isEmpty() || value.length > limit) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "$key is empty or longer than $limit characters")
            }
            if (value.any { it.isISOControl() }) {
                throw ExtensionFailure(ExtensionProblem.MALFORMED, "$key holds a control character")
            }
            return value
        }

        private fun strings(map: Map<*, *>, key: String): List<String> {
            val value = map[key] ?: return emptyList()
            val list = value as? List<*>
                ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "$key is not a list")
            if (list.size > MAX_LIST) {
                throw ExtensionFailure(ExtensionProblem.TOO_LARGE, "$key has ${list.size} entries, and $MAX_LIST is the most")
            }
            return list.map { item ->
                item as? String
                    ?: throw ExtensionFailure(ExtensionProblem.MALFORMED, "an entry of $key is not text")
            }
        }

        /** A plain relative path inside the package: no root, no `..`, no backslash. */
        private fun relative(path: String, where: String): String {
            val plain = path.isNotEmpty() &&
                !path.startsWith("/") &&
                !path.contains('\\') &&
                !path.contains("//") &&
                path.split('/').none { it.isEmpty() || it == "." || it == ".." }
            if (!plain) {
                throw ExtensionFailure(ExtensionProblem.UNSAFE, "$where is not a plain relative path: \"$path\"")
            }
            return path
        }
    }
}
