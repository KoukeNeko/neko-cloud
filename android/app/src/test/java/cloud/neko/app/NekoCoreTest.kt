package cloud.neko.app

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.double
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlinx.serialization.json.longOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class NekoCoreTest {
    @Test fun lanRouteProofMatchesServer() {
        // Same construction as nekod's routeProof: key = sha256hex(token)[:16], proof = HMAC-SHA256(sha256hex(token), nonce).
        assertEquals("1a7674eb4ee78df7" to "6df89b9563a90dbfbdca33a7e6c68a717e9140521986d499e3075e67b9c8a945", Route.proofFor("tok", "nonce"))
    }

    @Test fun adoptsOnlyNewSafeWan() {
        val cur = "https://old.tail1.ts.net"
        assertEquals("https://neko.tail1.ts.net", Route.adoptWan(cur, "https://neko.tail1.ts.net/"))
        assertEquals(null, Route.adoptWan(cur, cur))
        assertEquals(null, Route.adoptWan(cur, ""))
        assertEquals(null, Route.adoptWan(cur, "http://evil.example.com"))
        assertEquals("https://neko.tail1.ts.net", Route.adoptWan("http://192.168.1.24:8080", "https://neko.tail1.ts.net"))
    }

    private fun loadFixtures(): JsonObject {
        // Gradle runs unit tests with working directory at android/app.
        val candidates = listOf(
            File("../../shared/fixtures.json"),
            File("../shared/fixtures.json"),
            File("shared/fixtures.json"),
        )
        val file = candidates.firstOrNull { it.exists() }
            ?: error("Could not locate shared/fixtures.json from ${File(".").absolutePath}")
        return json.parseToJsonElement(file.readText()).jsonObject
    }

    @Test
    fun sharedFixturesConformance() {
        val fx = loadFixtures()

        for (el in fx["normalizeServer"]!!.jsonArray) {
            val o = el.jsonObject
            assertEquals(o["want"]!!.jsonPrimitive.content, normalizeServer(o["input"]!!.jsonPrimitive.content))
        }

        for (el in fx["validateDeviceName"]!!.jsonArray) {
            val o = el.jsonObject
            val input = o["input"]!!.jsonPrimitive.content
            val valid = o["valid"]!!.jsonPrimitive.boolean
            assertEquals("validateDeviceName($input)", valid, validateDeviceName(input) == null)
        }

        for (el in fx["defaultBackupFolder"]!!.jsonArray) {
            val o = el.jsonObject
            assertEquals(
                o["want"]!!.jsonPrimitive.content,
                defaultBackupFolder(o["platform"]!!.jsonPrimitive.content, o["name"]!!.jsonPrimitive.content),
            )
        }

        for (el in fx["fmtBytes"]!!.jsonArray) {
            val o = el.jsonObject
            assertEquals(o["want"]!!.jsonPrimitive.content, fmtBytes(o["input"]!!.jsonPrimitive.long))
        }

        for (el in fx["fmtDuration"]!!.jsonArray) {
            val o = el.jsonObject
            assertEquals(o["want"]!!.jsonPrimitive.content, fmtDuration(o["input"]?.jsonPrimitive?.longOrNull))
        }

        for (el in fx["assetHelpers"]!!.jsonArray) {
            val o = el.jsonObject
            val a = Asset(
                id = "t",
                path = o["path"]!!.jsonPrimitive.content,
                kind = o["kind"]!!.jsonPrimitive.content,
                width = o["width"]?.jsonPrimitive?.intOrNull,
                height = o["height"]?.jsonPrimitive?.intOrNull,
            )
            assertEquals(o["wantName"]!!.jsonPrimitive.content, a.name)
            assertEquals(o["wantFolder"]!!.jsonPrimitive.content, a.folder)
            assertEquals(o["wantIsVideo"]!!.jsonPrimitive.boolean, a.isVideo)
            assertEquals(o["wantAspect"]!!.jsonPrimitive.double, a.aspect, 1e-9)
        }

        val samples = fx["jsonSamples"]!!.jsonObject
        val af = json.decodeFromString<Asset>(samples["assetFull"]!!.toString())
        assertTrue(af.motion && af.thumbReady)
        assertEquals("京都", af.place)

        val am = json.decodeFromString<Asset>(samples["assetMinimal"]!!.toString())
        assertFalse(am.motion)
        assertNull(am.place)

        val tl = json.decodeFromString<Timeline>(samples["timeline"]!!.toString())
        assertEquals(1, tl.assets.size)
        assertTrue(tl.next.isNotEmpty())

        val cols = json.decodeFromString<Collections>(samples["collections"]!!.toString())
        assertEquals(12L, cols.favorites.count)
        assertEquals(2, cols.places.spots.size)

        val alb = json.decodeFromString<Album>(samples["album"]!!.toString())
        assertEquals(listOf("bob"), alb.members)

        val lib = json.decodeFromString<Library>(samples["library"]!!.toString())
        assertEquals(4_000_000_000_000L, lib.total)

        val dev = json.decodeFromString<BackupDeviceInfo>(samples["backupDevice"]!!.toString())
        assertEquals("手機備份/Pixel 9", dev.defaultFolder)
        assertEquals(128L, dev.items)
        assertNotNull(dev.lastSeen)
    }
}
