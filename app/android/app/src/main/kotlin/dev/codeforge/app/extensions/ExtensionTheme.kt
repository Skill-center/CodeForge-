package dev.codeforge.app.extensions

import dev.codeforge.app.search.MiniJson
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * A theme an extension contributes: the same twenty-three colours the app's
 * own `CfColors` holds, in a file the package carries (Phase 8 W3;
 * docs/EXTENSION_API.md §4.1).
 *
 * **The contrast gate runs here, at install.** CodeForge refuses one of its
 * own themes in CI when a text colour falls below 4.5:1 on a surface it can
 * appear on (`test/design_system/contrast_test.dart`, UI_DESIGN_SYSTEM §8);
 * an extension's theme is held to exactly the same pairs and the same
 * threshold. A theme that fails is refused with the failing pair and its
 * ratio named, because "this theme is rejected" is not something a theme
 * author can act on and "textSecondary on surfacePanel is 3.12:1" is.
 *
 * Two details are stricter than the app's own test, deliberately:
 *
 *   * **A surface must be opaque.** The app composes its own surfaces and
 *     knows what is behind them; a package does not, so a translucent
 *     surface would make the measured ratio a guess.
 *   * **A translucent foreground is measured composited over the surface.**
 *     The app's own tokens are opaque where it matters, so the two agree on
 *     them; a theme that writes `#FFFFFF40` is measured as what the eye
 *     actually gets, not as white.
 *
 * Nothing here is Android: the same arithmetic lives in Dart
 * (`lib/core/extensions/extension_theme.dart`), which builds the `CfColors`
 * the app paints with and re-checks the file it finds on disk. Kotlin decides
 * whether a package may be unpacked; Dart decides what the app will wear.
 */
data class ExtensionTheme(
    /** What the theme calls itself, for the picker. */
    val name: String,
    /** Dark or light: it must agree with the manifest's `dark`. */
    val dark: Boolean,
    /** Every key of [COLORS], as 0xAARRGGBB. */
    val colors: Map<String, Int>,
) {
    /** One measured pair, in the order the gate walks them. */
    data class Measured(val foreground: String, val background: String, val ratio: Double) {
        val passes: Boolean get() = ratio >= ExtensionTheme.MIN_CONTRAST

        /** `textSecondary on surfacePanel is 3.12:1`. */
        override fun toString(): String =
            "$foreground on $background is ${ExtensionTheme.round(ratio)}:1"
    }

    /** The colour at [key], as 0xAARRGGBB. */
    fun color(key: String): Int = colors.getValue(key)

    /** Every pair the gate measures, in order. Useful to a test and to a report. */
    fun audit(): List<Measured> {
        val measured = ArrayList<Measured>(PAIRS)
        for (foreground in FOREGROUNDS) {
            for (surface in SURFACES) {
                measured += measure(foreground, surface)
            }
        }
        for (token in SYNTAX) {
            measured += measure(token, "surfaceSunken")
        }
        measured += measure("onAccent", "accentEmber")
        return measured
    }

    private fun measure(foreground: String, background: String): Measured =
        Measured(foreground, background, contrast(color(foreground), color(background)))

    companion object {
        /** The one theme-file schema this build reads. */
        const val SCHEMA = 1L

        /** WCAG 2.x AA for body text, and the app's own floor. */
        const val MIN_CONTRAST = 4.5

        /** The four surfaces a foreground can land on. Each must be opaque. */
        val SURFACES = listOf("surfaceBase", "surfacePanel", "surfaceRaised", "surfaceSunken")

        /** Text and status colours, measured on every surface. */
        val FOREGROUNDS = listOf(
            "textPrimary", "textSecondary", "accentEmber",
            "success", "warning", "danger", "info",
        )

        /** Code colours, measured on the editor's surface, which is the sunken one. */
        val SYNTAX = listOf(
            "syntaxKeyword", "syntaxString", "syntaxNumber", "syntaxFunction",
            "syntaxType", "syntaxComment", "syntaxOperator",
        )

        /**
         * Colours a theme must set but the gate does not measure: disabled
         * text, the two borders, and the accent's own wash. WCAG exempts
         * disabled controls and leaves non-text contrast to a lower bar; a
         * theme that dims them is making a choice, not a mistake.
         */
        val UNMEASURED = listOf("textDisabled", "borderSubtle", "borderStrong", "accentEmberSoft")

        /**
         * Every colour a theme must set: the fields of `CfColors`, in that
         * order, no more and no less. `extension_theme_test.dart` holds this
         * list equal to the Dart one and to the token class itself, so a
         * colour cannot be added to the app without a theme being asked for
         * it. The four groups above partition it exactly.
         */
        val COLORS = listOf(
            "surfaceBase", "surfacePanel", "surfaceRaised", "surfaceSunken",
            "borderSubtle", "borderStrong",
            "textPrimary", "textSecondary", "textDisabled",
            "accentEmber", "accentEmberSoft", "onAccent",
            "success", "warning", "danger", "info",
            "syntaxKeyword", "syntaxString", "syntaxNumber", "syntaxFunction",
            "syntaxType", "syntaxComment", "syntaxOperator",
        )

        /** How many pairs [audit] measures: 7 × 4 surfaces, 7 on sunken, and the accent's own. */
        const val PAIRS = 36

        private const val MAX_NAME = 60
        private val TOP = setOf("schema", "name", "dark", "colors")
        private val HEX = Regex("^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$")

        /**
         * [text] as a theme, or an [ExtensionFailure] naming what is wrong.
         * [where] is the path inside the package, so a package with four
         * themes says which one. Pass the manifest's [dark] to have the file
         * held to what the manifest promised.
         */
        fun parse(text: String, where: String, dark: Boolean? = null): ExtensionTheme {
            val document = try {
                MiniJson.parse(text)
            } catch (notJson: IllegalArgumentException) {
                throw refuse("$where is not JSON: ${notJson.message}", notJson)
            }
            val root = document as? Map<*, *> ?: throw refuse("$where is not an object")
            unknown(root, TOP, where)

            val schema = root["schema"] as? Long ?: throw refuse("$where does not say which schema it is")
            if (schema != SCHEMA) {
                throw ExtensionFailure(
                    ExtensionProblem.INCOMPATIBLE,
                    "$where is theme schema $schema; this app reads $SCHEMA",
                )
            }
            val name = root["name"] as? String ?: throw refuse("$where does not name itself")
            if (name.isEmpty() || name.length > MAX_NAME || name.any { it.isISOControl() }) {
                throw refuse("$where has a name that is empty, longer than $MAX_NAME characters, or not plain text")
            }
            val isDark = root["dark"] as? Boolean
                ?: throw refuse("$where does not say whether it is dark")
            if (dark != null && isDark != dark) {
                throw refuse(
                    "the manifest calls $where ${word(dark)} and the file calls itself ${word(isDark)}",
                )
            }

            val table = root["colors"] as? Map<*, *> ?: throw refuse("$where has no colors object")
            unknown(table, COLORS.toSet(), "$where colors")
            val colors = LinkedHashMap<String, Int>(COLORS.size)
            for (key in COLORS) {
                val value = table[key] as? String
                    ?: throw refuse("$where does not set $key, and a theme sets every colour")
                if (!HEX.matches(value)) {
                    throw refuse("$where: $key is \"$value\", and a colour is #RRGGBB or #RRGGBBAA")
                }
                colors[key] = argb(value)
            }
            for (surface in SURFACES) {
                if (alpha(colors.getValue(surface)) != 0xFF) {
                    throw refuse("$where: $surface is see-through, and a surface must be solid")
                }
            }

            val theme = ExtensionTheme(name = name, dark = isDark, colors = colors)
            val failed = theme.audit().firstOrNull { !it.passes }
            if (failed != null) {
                throw refuse(
                    "the theme \"$name\" is not readable: $failed, and text must reach " +
                        "$MIN_CONTRAST:1 (docs/UI_DESIGN_SYSTEM.md §8)",
                )
            }
            return theme
        }

        /** The WCAG 2.x contrast ratio of two 0xAARRGGBB colours, [a] over [b]. */
        fun contrast(a: Int, b: Int): Double {
            val over = flatten(a, b)
            val first = luminance(over)
            val second = luminance(b)
            return (max(first, second) + 0.05) / (min(first, second) + 0.05)
        }

        /** [color] composited over the opaque [background]; an opaque colour is itself. */
        fun flatten(color: Int, background: Int): Int {
            val a = alpha(color)
            if (a == 0xFF) return color
            val weight = a / 255.0
            fun mix(shift: Int): Int {
                val front = (color shr shift) and 0xFF
                val back = (background shr shift) and 0xFF
                return (front * weight + back * (1 - weight)).toInt().coerceIn(0, 255)
            }
            return (0xFF shl 24) or (mix(16) shl 16) or (mix(8) shl 8) or mix(0)
        }

        /** WCAG relative luminance of an opaque 0xAARRGGBB colour. */
        fun luminance(argb: Int): Double {
            fun channel(shift: Int): Double {
                val value = ((argb shr shift) and 0xFF) / 255.0
                return if (value <= 0.04045) value / 12.92 else ((value + 0.055) / 1.055).pow(2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }

        /** `#RRGGBB` or `#RRGGBBAA` (CSS order) as 0xAARRGGBB. */
        fun argb(hex: String): Int {
            val digits = hex.substring(1)
            val rgb = digits.substring(0, 6).toInt(16)
            val a = if (digits.length == 8) digits.substring(6, 8).toInt(16) else 0xFF
            return (a shl 24) or rgb
        }

        private fun alpha(argb: Int): Int = (argb shr 24) and 0xFF

        private fun word(dark: Boolean): String = if (dark) "dark" else "light"

        /** Two decimals, with a dot, whatever the device's locale is. */
        fun round(ratio: Double): String {
            val hundredths = Math.round(ratio * 100.0)
            return "${hundredths / 100}.${(hundredths % 100).toString().padStart(2, '0')}"
        }

        private fun unknown(map: Map<*, *>, allowed: Set<String>, where: String) {
            for (key in map.keys) {
                val name = key as? String ?: throw refuse("$where has a key that is not a name")
                if (name !in allowed) {
                    throw refuse("$where has a field this version does not know: $name")
                }
            }
        }

        private fun refuse(message: String, cause: Throwable? = null): ExtensionFailure =
            ExtensionFailure(ExtensionProblem.MALFORMED, message, cause)
    }
}
