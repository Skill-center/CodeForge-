package dev.codeforge.app.extensions

import java.util.concurrent.ConcurrentHashMap

/**
 * The permissions the v1 API needs (EXTENSION_API §5, §9): the three the
 * manifest may declare. A method with no permission is open to any loaded
 * extension, as the table in §5 says.
 */
object ExtensionPermissions {
    const val WORKSPACE_READ = "workspace.read"
    const val WORKSPACE_WRITE = "workspace.write"
    const val EDITOR_WRITE = "editor.write"

    /** The permission [method] needs, or null when it needs none. */
    fun required(method: String): String? = when (method) {
        "workspace.readFile", "workspace.list", "workspace.onChange" -> WORKSPACE_READ
        "editor.insert" -> EDITOR_WRITE
        else -> null
    }
}

/**
 * What the app does for an API call the grant gate let through. Runs on the
 * supervisor's thread and must not block; it answers when it is ready.
 */
fun interface ApiBackend {
    fun call(extensionId: String, method: String, params: Map<String, Any?>, answer: (ApiAnswer) -> Unit)
}

/**
 * The app's grant check (EXTENSION_API §9; PHASE_8_PLAN W5): every API call
 * is checked here, in the app's process, before anything it names is touched.
 * The app keeps each extension's granted permissions with [grant] and
 * [revoke] as the user answers, and a call with no grant is refused without
 * reaching [backend]. Fail closed: an extension with no grant set has none.
 *
 * [backend] is null until the app's side of the API exists; a call that
 * passes its grant then answers `refused` with its method, so nothing is
 * silently accepted.
 */
class ExtensionGrantGate(private val backend: ApiBackend?) : ApiGate {
    private val grants = ConcurrentHashMap<String, Set<String>>()

    /** Sets what [extensionId] is granted now: the whole set, not an addition. */
    fun grant(extensionId: String, permissions: Set<String>) {
        grants[extensionId] = permissions.toSet()
    }

    /** Takes back everything [extensionId] was granted. */
    fun revoke(extensionId: String) {
        grants.remove(extensionId)
    }

    /** The permissions [extensionId] holds now. */
    fun granted(extensionId: String): Set<String> = grants[extensionId] ?: emptySet()

    override fun call(extensionId: String, method: String, params: Map<String, Any?>, answer: (ApiAnswer) -> Unit) {
        val needed = ExtensionPermissions.required(method)
        if (needed != null && needed !in granted(extensionId)) {
            answer(ApiAnswer.Refused("refused", "$extensionId has no grant for $needed"))
            return
        }
        val target = backend
        if (target == null) {
            answer(ApiAnswer.Refused("refused", "$method is not available in this build"))
        } else {
            target.call(extensionId, method, params, answer)
        }
    }
}
