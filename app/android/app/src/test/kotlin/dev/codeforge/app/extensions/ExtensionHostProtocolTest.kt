package dev.codeforge.app.extensions

import dev.codeforge.app.search.MiniJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The Kotlin side of the extension host's protocol v1, against the shared
 * fixtures in extension-host/test/fixtures/protocol/: the host runs the same
 * files under vitest (protocol.test.ts), so both ends accept and refuse
 * exactly the same messages.
 */
class ExtensionHostProtocolTest {
    private val fixtures: File = generateSequence(File(System.getProperty("user.dir") ?: ".").absoluteFile) { it.parentFile }
        .map { File(it, "extension-host/test/fixtures/protocol") }
        .firstOrNull { it.isDirectory } ?: throw AssertionError("extension-host/test/fixtures/protocol not found")

    private fun load(kind: String): List<Pair<String, Map<String, Any?>>> =
        File(fixtures, kind).listFiles { file -> file.name.endsWith(".json") }!!
            .sortedBy { it.name }
            .map { file -> file.name to (MiniJson.parse(file.readText()) as Map<String, Any?>) }

    private fun sideOf(name: Any?): HostSide = if (name == "app") HostSide.APP else HostSide.HOST

    @Test
    fun theValidFixturesAreAcceptedAsTheyAre() {
        val valid = load("valid")
        assertEquals(18, valid.size)
        for ((name, fixture) in valid) {
            val checked = HostProtocol.checkMessage(fixture["message"], sideOf(fixture["from"]))
            assertTrue("$name: $checked", checked is HostChecked.Accepted)
        }
    }

    @Test
    fun theInvalidFixturesAreRefusedWithTheirCodes() {
        val invalid = load("invalid")
        assertEquals(28, invalid.size)
        for ((name, fixture) in invalid) {
            val checked = HostProtocol.checkMessage(fixture["message"], sideOf(fixture["from"]))
            assertTrue("$name was accepted", checked is HostChecked.Refused)
            assertEquals(name, fixture["code"], (checked as HostChecked.Refused).code)
        }
    }

    @Test
    fun aLineThatIsNotJsonOrIsTooLongIsRefusedBeforeItIsParsed() {
        assertEquals("bad_json", (HostProtocol.checkLine("{\"v\":1,", HostSide.APP) as HostChecked.Refused).code)
        val huge = "\"" + "x".repeat(HostProtocol.MAX_LINE_CHARS) + "\""
        assertEquals("too_large", (HostProtocol.checkLine(huge, HostSide.APP) as HostChecked.Refused).code)
    }

    @Test
    fun aDeeplyNestedLineIsRefusedNotFatal() {
        val nested = "[".repeat(200_000) + "]".repeat(200_000)
        assertEquals("bad_json", (HostProtocol.checkLine(nested, HostSide.HOST) as HostChecked.Refused).code)
    }

    @Test
    fun encodeWritesWhatJsonStringifyWrites() {
        assertEquals("\"a\\u0001\\n\\\"\\\\\"", HostProtocol.encode("a\u0001\n\"\\"))
        assertEquals("{\"n\":3,\"ok\":true,\"tags\":[null,\"x\"]}", HostProtocol.encode(linkedMapOf("n" to 3L, "ok" to true, "tags" to listOf(null, "x"))))
        assertEquals("\"\\ud800\"", HostProtocol.encode("\ud800"))
    }

    @Test
    fun aLineWrittenByEncodeReadsBackAsTheSameEnvelope() {
        val line = HostProtocol.line(7, "api.call", mapOf("extensionId" to "forge.demo", "method" to "ui.notify", "params" to mapOf("message" to "hi")))
        assertTrue(line.endsWith("\n"))
        assertFalse(line.dropLast(1).contains('\n'))
        val checked = HostProtocol.checkLine(line.dropLast(1), HostSide.HOST)
        assertTrue(checked is HostChecked.Accepted)
        assertEquals(7L, (checked as HostChecked.Accepted).id)
        assertNotNull(checked.payload["params"])
    }
}
