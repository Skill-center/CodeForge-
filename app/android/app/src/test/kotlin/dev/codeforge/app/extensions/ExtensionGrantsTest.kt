package dev.codeforge.app.extensions

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList

class ExtensionGrantsTest {
    private val id = "forge.demo"

    private class Recording : ApiBackend {
        val calls = CopyOnWriteArrayList<String>()

        override fun call(extensionId: String, method: String, params: Map<String, Any?>, answer: (ApiAnswer) -> Unit) {
            calls.add("$extensionId $method $params")
            answer(ApiAnswer.Value("ok"))
        }
    }

    private fun ask(gate: ApiGate, method: String, params: Map<String, Any?> = emptyMap()): ApiAnswer {
        var answer: ApiAnswer? = null
        gate.call(id, method, params) { answer = it }
        return answer ?: throw AssertionError("$method was not answered")
    }

    @Test
    fun aCallThatNeedsAGrantIsRefusedWithoutOneAndNeverReachesTheBackend() {
        val backend = Recording()
        val gate = ExtensionGrantGate(backend)

        val refused = ask(gate, "workspace.readFile", mapOf("path" to "a.txt")) as ApiAnswer.Refused
        assertEquals("refused", refused.code)
        assertTrue(refused.message, refused.message.contains("workspace.read"))
        assertEquals(emptyList<String>(), backend.calls.toList())
    }

    @Test
    fun aGrantOpensExactlyTheCallsItNames() {
        val backend = Recording()
        val gate = ExtensionGrantGate(backend)
        gate.grant(id, setOf("workspace.read"))

        assertEquals(ApiAnswer.Value("ok"), ask(gate, "workspace.readFile", mapOf("path" to "a.txt")))
        assertEquals(ApiAnswer.Value("ok"), ask(gate, "workspace.list", mapOf("path" to ".")))
        // editor.insert needs editor.write, which this extension was not granted.
        assertEquals("refused", (ask(gate, "editor.insert", mapOf("text" to "x")) as ApiAnswer.Refused).code)
        assertEquals(2, backend.calls.size)
    }

    @Test
    fun methodsThatNeedNoPermissionAreOpenToAnyLoadedExtension() {
        val backend = Recording()
        val gate = ExtensionGrantGate(backend)
        assertEquals(ApiAnswer.Value("ok"), ask(gate, "ui.notify", mapOf("message" to "hi")))
        assertEquals(ApiAnswer.Value("ok"), ask(gate, "storage.set", mapOf("key" to "k", "value" to 1L)))
        assertEquals(2, backend.calls.size)
    }

    @Test
    fun revokingTakesBackEveryGrant() {
        val backend = Recording()
        val gate = ExtensionGrantGate(backend)
        gate.grant(id, setOf("workspace.read", "editor.write"))
        gate.revoke(id)

        assertEquals(emptySet<String>(), gate.granted(id))
        assertEquals("refused", (ask(gate, "workspace.readFile") as ApiAnswer.Refused).code)
        assertEquals(emptyList<String>(), backend.calls.toList())
    }

    @Test
    fun aGrantIsTheWholeSetNotAnAddition() {
        val gate = ExtensionGrantGate(Recording())
        gate.grant(id, setOf("workspace.read", "editor.write"))
        gate.grant(id, setOf("editor.write"))
        assertEquals(setOf("editor.write"), gate.granted(id))
    }

    @Test
    fun withNoBackendAGrantedCallIsRefusedAsNotAvailableNotAccepted() {
        val gate = ExtensionGrantGate(null)
        gate.grant(id, setOf("workspace.read"))
        val refused = ask(gate, "workspace.readFile", mapOf("path" to "a.txt")) as ApiAnswer.Refused
        assertEquals("refused", refused.code)
        assertTrue(refused.message, refused.message.contains("not available"))
    }

    @Test
    fun everyMethodOfTheWireProtocolIsKnownToTheGate() {
        for (method in HostProtocol.API_METHODS) {
            val needed = ExtensionPermissions.required(method)
            assertTrue("$method needs an unknown permission", needed == null || needed in setOf("workspace.read", "workspace.write", "editor.write"))
        }
    }
}
