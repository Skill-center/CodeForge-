package dev.codeforge.app.extensions

import dev.codeforge.app.search.MiniJson

/**
 * The extension host's protocol, version 1: the Kotlin mirror of
 * extension-host/src/protocol.ts (Phase 8 W5, ADR-0017, EXTENSION_API §6.1).
 * A rule changed on one side changes the other, with a fixture: the shared
 * files in extension-host/test/fixtures/protocol/ are run by vitest and by
 * ExtensionHostProtocolTest.
 *
 * One JSON object per line: `{"v": 1, "id", "type", "payload"}`.
 */
object HostProtocol {
    const val VERSION = 1L
    const val MAX_LINE_CHARS = 2 * 1024 * 1024
    const val MAX_SOURCE_CHARS = 1024 * 1024
    const val MAX_STORAGE_VALUE_CHARS = 64 * 1024
    const val MAX_DECORATIONS = 1000
    const val MAX_INSERT_CHARS = 1024 * 1024
    const val MAX_ERROR_CHARS = 1000
    const val MAX_ID = 2147483647L
    const val RESPONSE = "response"

    private const val MAX_SAFE_INTEGER = 9007199254740991L
    private const val MAX_DEPTH = 64

    private val EXTENSION_ID = Regex("[a-z][a-z0-9]*(\\.[a-z0-9][a-z0-9-]*)+")
    private val COMMAND_ID = Regex("[a-z][A-Za-z0-9]*(\\.[A-Za-z0-9]+)+")

    val APP_REQUESTS = setOf("ext.ping", "ext.load", "ext.activate", "ext.command", "ext.unload")
    val HOST_REQUESTS = setOf("api.call")

    val API_METHODS = setOf(
        "ui.notify",
        "ui.statusBar",
        "workspace.readFile",
        "workspace.list",
        "editor.insert",
        "editor.selection",
        "editor.decorate",
        "storage.get",
        "storage.set",
    )

    val ERROR_CODES = setOf(
        "bad_json",
        "bad_envelope",
        "unsupported_version",
        "unknown_type",
        "bad_payload",
        "too_large",
        "unknown_extension",
        "already_loaded",
        "not_active",
        "unknown_command",
        "activation_failed",
        "handler_failed",
        "refused",
        "unavailable",
        "unloaded",
        "internal",
    )

    fun isExtensionId(value: Any?): Boolean =
        value is String && value.length <= 64 && EXTENSION_ID.matches(value)

    fun isCommandId(value: Any?): Boolean =
        value is String && value.length <= 100 && COMMAND_ID.matches(value)

    /**
     * Checks one line that arrived from [from]. Accepted, or refused with the
     * id it was sent under (null when it had none that is valid).
     */
    fun checkLine(line: String, from: HostSide): HostChecked {
        if (line.length > MAX_LINE_CHARS) {
            return HostChecked.Refused(null, "too_large", "a message is larger than 2 MiB")
        }
        val raw = try {
            MiniJson.parse(line)
        } catch (bad: IllegalArgumentException) {
            return HostChecked.Refused(null, "bad_json", "the line is not JSON")
        } catch (deep: StackOverflowError) {
            return HostChecked.Refused(null, "bad_json", "the line nests too deep")
        }
        return checkMessage(raw, from)
    }

    /** Checks a decoded message that arrived from [from]. */
    fun checkMessage(raw: Any?, from: HostSide): HostChecked {
        val message = objectOf(raw) ?: return refuse(null, "bad_envelope", "a message is an object")
        exactKeys(message, listOf("v", "id", "type", "payload"))?.let { return refuse(null, "bad_envelope", it) }
        val id = wholeNumber(message["id"])?.takeIf { it in 1L..MAX_ID }
        if (wholeNumber(message["v"]) != VERSION) {
            return refuse(id, "unsupported_version", "version ${message["v"]} is not $VERSION")
        }
        if (id == null) return refuse(null, "bad_envelope", "id is an integer from 1")
        val type = message["type"] as? String ?: return refuse(id, "bad_envelope", "type is a string")
        val payload = objectOf(message["payload"]) ?: return refuse(id, "bad_envelope", "payload is an object")
        if (type == RESPONSE) return checkResponse(id, payload)
        val allowed = if (from == HostSide.APP) APP_REQUESTS else HOST_REQUESTS
        if (type !in allowed) {
            return refuse(id, "unknown_type", "\"$type\" is not a ${if (from == HostSide.APP) "app" else "host"} request")
        }
        val problem = if (from == HostSide.APP) appRequestProblem(type, payload) else apiPayloadProblem(payload)
        return if (problem == null) HostChecked.Accepted(id, type, payload) else refuse(id, "bad_payload", problem)
    }

    /** The payload of an `api.call`, checked per method; null when well formed. */
    fun apiPayloadProblem(payload: Map<String, Any?>): String? {
        exactKeys(payload, listOf("extensionId", "method", "params"))?.let { return it }
        if (!isExtensionId(payload["extensionId"])) return "extensionId is not an extension id"
        val method = payload["method"] as? String
        if (method == null || method !in API_METHODS) return "method \"${payload["method"]}\" is not in the API"
        val params = objectOf(payload["params"]) ?: return "params is an object"
        return paramsProblem(method, params)
    }

    /** The params of one API method (EXTENSION_API §5); null when well formed. */
    fun paramsProblem(method: String, params: Map<String, Any?>): String? = when (method) {
        "ui.notify" -> exactKeys(params, listOf("message"))
            ?: if (text(params["message"], MAX_ERROR_CHARS)) null else "message is text up to 1000 characters"
        "ui.statusBar" -> exactKeys(params, listOf("text"))
            ?: if (text(params["text"], 200)) null else "text is text up to 200 characters"
        "workspace.readFile", "workspace.list" -> exactKeys(params, listOf("path"))
            ?: if (text(params["path"], 1024)) null else "path is text up to 1024 characters"
        "editor.insert" -> exactKeys(params, listOf("text"))
            ?: if (text(params["text"], MAX_INSERT_CHARS)) null else "text is text up to 1 MiB"
        "editor.selection" -> exactKeys(params, emptyList())
        "editor.decorate" -> decorateProblem(params)
        "storage.get" -> exactKeys(params, listOf("key"))
            ?: if (isKey(params["key"])) null else "key is text from 1 to 128 characters"
        "storage.set" -> exactKeys(params, listOf("key", "value")) ?: when {
            !isKey(params["key"]) -> "key is text from 1 to 128 characters"
            !isJson(params["value"]) -> "value is not JSON"
            encode(params["value"]).length > MAX_STORAGE_VALUE_CHARS -> "value is larger than 64 KiB"
            else -> null
        }
        else -> "no check for $method"
    }

    private fun decorateProblem(params: Map<String, Any?>): String? {
        exactKeys(params, listOf("ranges"))?.let { return it }
        val tooMany = "ranges is a list of up to $MAX_DECORATIONS"
        val ranges = params["ranges"] as? List<*> ?: return tooMany
        if (ranges.size > MAX_DECORATIONS) return tooMany
        for (item in ranges) {
            val range = objectOf(item) ?: return "a range is an object"
            exactKeys(range, listOf("from", "to", "className"))?.let { return it }
            val from = position(range["from"]) ?: return "from is a position"
            val to = position(range["to"])
            if (to == null || to < from) return "to is a position from from on"
            if (!text(range["className"], 64)) return "className is text up to 64 characters"
        }
        return null
    }

    private fun checkResponse(id: Long, payload: Map<String, Any?>): HostChecked {
        if (payload["ok"] == true) {
            for (key in payload.keys) {
                if (key != "ok" && key != "value") return refuse(id, "bad_payload", "unknown field \"$key\"")
            }
            if (payload.containsKey("value") && !isJson(payload["value"])) {
                return refuse(id, "bad_payload", "value is not JSON")
            }
            return HostChecked.Accepted(id, RESPONSE, payload)
        }
        if (payload["ok"] == false) {
            exactKeys(payload, listOf("ok", "error"))?.let { return refuse(id, "bad_payload", it) }
            val error = objectOf(payload["error"]) ?: return refuse(id, "bad_payload", "error is an object")
            exactKeys(error, listOf("code", "message"))?.let { return refuse(id, "bad_payload", it) }
            val code = error["code"] as? String
            if (code == null || code !in ERROR_CODES) return refuse(id, "bad_payload", "error.code is not a protocol code")
            if (!text(error["message"], MAX_ERROR_CHARS)) {
                return refuse(id, "bad_payload", "error.message is text up to 1000 characters")
            }
            return HostChecked.Accepted(id, RESPONSE, payload)
        }
        return refuse(id, "bad_payload", "ok is true or false")
    }

    private fun appRequestProblem(type: String, payload: Map<String, Any?>): String? = when (type) {
        "ext.ping" -> exactKeys(payload, emptyList())
        "ext.load" -> exactKeys(payload, listOf("extensionId", "source")) ?: when {
            !isExtensionId(payload["extensionId"]) -> "extensionId is not an extension id"
            !text(payload["source"], MAX_SOURCE_CHARS) -> "source is text up to 1 MiB"
            else -> null
        }
        "ext.activate", "ext.unload" -> exactKeys(payload, listOf("extensionId"))
            ?: if (isExtensionId(payload["extensionId"])) null else "extensionId is not an extension id"
        "ext.command" -> exactKeys(payload, listOf("extensionId", "commandId")) ?: when {
            !isExtensionId(payload["extensionId"]) -> "extensionId is not an extension id"
            !isCommandId(payload["commandId"]) -> "commandId is not a command id"
            else -> null
        }
        else -> "no check for $type"
    }

    private fun refuse(id: Long?, code: String, message: String) = HostChecked.Refused(id, code, message)

    private fun isKey(value: Any?): Boolean = text(value, 128) && (value as String).isNotEmpty()

    private fun text(value: Any?, max: Int): Boolean = value is String && value.length <= max

    /** A position: a whole number from 0 to 2^53 - 1. */
    private fun position(value: Any?): Long? = wholeNumber(value)?.takeIf { it in 0L..MAX_SAFE_INTEGER }

    /** A whole number, as JSON.parse would make it: a Long, or a Double with no fraction. */
    fun wholeNumber(value: Any?): Long? = when (value) {
        is Long -> value
        is Double -> if (value.isFinite() && value == Math.floor(value) && Math.abs(value) <= MAX_SAFE_INTEGER) value.toLong() else null
        else -> null
    }

    /** Null when [map] has exactly [keys]; else the first difference. */
    private fun exactKeys(map: Map<String, Any?>, keys: List<String>): String? {
        for (key in map.keys) {
            if (key !in keys) return "unknown field \"$key\""
        }
        for (key in keys) {
            if (!map.containsKey(key)) return "missing field \"$key\""
        }
        return null
    }

    /** Whether [value] is JSON, as the parser makes it. */
    fun isJson(value: Any?, depth: Int = 0): Boolean {
        if (depth > MAX_DEPTH) return false
        return when (value) {
            null, is String, is Boolean, is Long -> true
            is Double -> value.isFinite()
            is List<*> -> value.all { isJson(it, depth + 1) }
            is Map<*, *> -> value.values.all { isJson(it, depth + 1) }
            else -> false
        }
    }

    @Suppress("UNCHECKED_CAST")
    fun objectOf(value: Any?): Map<String, Any?>? = if (value is Map<*, *>) value as Map<String, Any?> else null

    /**
     * JSON text for [value], as JSON.stringify writes it: the same escapes,
     * so the same length the host measures. Lone surrogates are escaped too.
     */
    fun encode(value: Any?): String {
        val out = StringBuilder()
        writeValue(out, value)
        return out.toString()
    }

    /** One envelope as a line: `{"v","id","type","payload"}` and a line break. */
    fun line(id: Long, type: String, payload: Map<String, Any?>): String {
        val envelope = linkedMapOf<String, Any?>("v" to VERSION, "id" to id, "type" to type, "payload" to payload)
        return encode(envelope) + "\n"
    }

    private fun writeValue(out: StringBuilder, value: Any?) {
        when (value) {
            null -> out.append("null")
            is String -> writeString(out, value)
            is Boolean -> out.append(if (value) "true" else "false")
            is Long -> out.append(value)
            is Int -> out.append(value)
            is Double -> out.append(if (value == Math.floor(value) && Math.abs(value) < 1e21) value.toLong().toString() else value.toString())
            is Map<*, *> -> {
                out.append('{')
                var first = true
                for ((key, item) in value) {
                    if (!first) out.append(',')
                    first = false
                    writeString(out, key as String)
                    out.append(':')
                    writeValue(out, item)
                }
                out.append('}')
            }
            is List<*> -> {
                out.append('[')
                value.forEachIndexed { index, item ->
                    if (index > 0) out.append(',')
                    writeValue(out, item)
                }
                out.append(']')
            }
            else -> out.append("null")
        }
    }

    private fun writeString(out: StringBuilder, text: String) {
        out.append('"')
        var index = 0
        while (index < text.length) {
            val c = text[index]
            when {
                c == '"' -> out.append("\\\"")
                c == '\\' -> out.append("\\\\")
                c == '\b' -> out.append("\\b")
                c == '\u000C' -> out.append("\\f")
                c == '\n' -> out.append("\\n")
                c == '\r' -> out.append("\\r")
                c == '\t' -> out.append("\\t")
                c < ' ' -> out.append(String.format("\\u%04x", c.code))
                Character.isHighSurrogate(c) && index + 1 < text.length && Character.isLowSurrogate(text[index + 1]) -> {
                    out.append(c).append(text[index + 1])
                    index++
                }
                Character.isSurrogate(c) -> out.append(String.format("\\u%04x", c.code))
                else -> out.append(c)
            }
            index++
        }
        out.append('"')
    }
}

/** Which side sent a message. */
enum class HostSide { APP, HOST }

/** What the protocol made of one line: accepted, or refused with its code. */
sealed interface HostChecked {
    /** A well-formed message: its id, its type and its payload. */
    class Accepted(val id: Long, val type: String, val payload: Map<String, Any?>) : HostChecked

    /** A refused message, with the id it was sent under when that is valid. */
    class Refused(val id: Long?, val code: String, val message: String) : HostChecked
}
