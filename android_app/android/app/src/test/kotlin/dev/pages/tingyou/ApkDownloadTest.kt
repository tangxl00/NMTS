package dev.pages.tingyou

import java.io.ByteArrayInputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class ApkDownloadTest {
    @get:Rule val tmp = TemporaryFolder()
    private val github = "https://github.com/tangxl00/tingshu/releases/download/v1.0.0/tingyou-android-release.apk"
    private val mirror = "https://gh-proxy.com/$github"
    private val apk = byteArrayOf(0x50, 0x4b, 3, 4) + ByteArray(65536) { it.toByte() }
    private val digest = MessageDigest.getInstance("SHA-256").digest(apk).joinToString("") { "%02x".format(it) }
    private val request = ApkRequest("1.0.0", listOf(github), apk.size.toLong(), digest)
    private val complete = Reply(200, apk)
    private val interrupted = Reply(200, apk.copyOf(4096), length = apk.size)
    private val suffix = Reply(206, apk.copyOfRange(4096, apk.size), "bytes 4096-65539/65540")

    private data class Reply(
        val status: Int,
        val body: ByteArray,
        val range: String? = null,
        val length: Int = body.size,
        val delayPerChunkMs: Long = 0L,
    )

    private val clock = AtomicLong()

    private fun downloader(signed: Boolean = true, reply: (URL, String?) -> Reply) =
        ApkDownload(tmp.root, { _, version -> signed && version == "1.0.0" }, nowMs = clock::get, open = { address ->
            object : HttpURLConnection(address) {
                private val response by lazy { reply(address, getRequestProperty("Range")) }
                override fun getResponseCode() = response.status
                override fun getHeaderField(name: String?) = when (name) {
                    "Content-Range" -> response.range
                    "Content-Length" -> response.length.toString()
                    else -> null
                }
                override fun getInputStream(): ByteArrayInputStream = object : ByteArrayInputStream(response.body) {
                    // Simulate one network chunk at a time, without real sleeps.
                    override fun available() = 0
                    override fun read(dst: ByteArray, offset: Int, length: Int): Int {
                        clock.addAndGet(response.delayPerChunkMs)
                        return super.read(dst, offset, minOf(length, 4096))
                    }
                }
                override fun connect() {}
                override fun disconnect() {}
                override fun usingProxy() = false
            }
        })

    private fun interrupt(req: ApkRequest = request) {
        assertThrows(IOException::class.java) {
            downloader { _, range ->
                assertEquals(null, range)
                interrupted
            }.download(req)
        }
    }

    @Test fun resumesAcrossRestartsAndReusesVerifiedFile() {
        interrupt()
        val file = downloader { _, range ->
            assertEquals("bytes=4096-", range)
            suffix
        }.download(request)
        assertArrayEquals(apk, file.readBytes())
        assertEquals(file, downloader { _, _ -> error("Unexpected network call") }.download(request))
    }

    @Test fun fullResponseToRangeReplacesPrefix() {
        interrupt()
        val file = downloader { _, range ->
            assertEquals("bytes=4096-", range)
            complete
        }.download(request)
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun recoversVerifiedCompletePartBeforeAnyNetworkCall() {
        interrupt()
        val part = tmp.root.listFiles()!!.single()
        part.writeBytes(apk)
        val file = downloader { _, _ -> error("Unnecessary download") }.download(request)
        assertTrue(!part.exists() && !file.name.endsWith(".part.apk"))
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun discardsCorruptCompletePartBeforeRestarting() {
        interrupt()
        tmp.root.listFiles()!!.single().writeBytes(ByteArray(apk.size))
        val file = downloader { _, range ->
            assertEquals(null, range)
            complete
        }.download(request)
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun rejectedOrIncorrectRangeRetriesOnceWithoutRange() {
        for (bad in listOf(suffix.copy(status = 416), suffix.copy(range = "bytes 0-65539/65540"),
            suffix.copy(range = null), suffix.copy(body = ByteArray(suffix.length)))) {
            interrupt()
            val ranges = mutableListOf<String?>()
            val file = downloader { _, range ->
                ranges.add(range)
                if (range == null) complete else bad
            }.download(request)
            assertEquals(listOf("bytes=4096-", null), ranges)
            assertArrayEquals(apk, file.readBytes())
            assertTrue(file.delete())
        }
    }

    @Test fun missingHashDisablesPartialReuse() {
        val req = request.copy(sha256 = null)
        interrupt(req)
        assertTrue(tmp.root.listFiles()!!.isEmpty())
        val file = downloader { _, range ->
            assertEquals(null, range)
            complete
        }.download(req)
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun rejectsWrongHashSignatureAndHtml() {
        assertThrows(IOException::class.java) {
            downloader { _, _ -> complete }.download(request.copy(sha256 = "0".repeat(64)))
        }
        assertThrows(IOException::class.java) {
            downloader(signed = false) { _, _ -> complete }.download(request)
        }
        assertThrows(IOException::class.java) {
            downloader { _, _ -> Reply(200, "<html>".toByteArray()) }
                .download(request.copy(size = null, sha256 = null))
        }
        assertTrue(tmp.root.listFiles()!!.isEmpty())
    }

    @Test fun firstSuccessfulProbeWinsAndTruncatedMirrorResumesOnGithub() {
        val started = CountDownLatch(1)
        val calls = mutableListOf<Pair<String, String?>>()
        val file = downloader { address, range ->
            val host = address.host
            if (range == "bytes=0-32767") {
                if (host == "github.com") {
                    started.await(5, TimeUnit.SECONDS)
                    Reply(503, byteArrayOf())
                } else Reply(206, apk.copyOf(32768), "bytes 0-32767/65540")
            } else {
                started.countDown()
                calls.add(host to range)
                if (host == "github.com") suffix else interrupted
            }
        }.download(request.copy(urls = listOf(github, mirror)))
        assertEquals(listOf("gh-proxy.com" to null, "github.com" to "bytes=4096-"), calls)
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun failedProbesFallBackToOriginalOrder() {
        val calls = mutableListOf<String>()
        val file = downloader { address, range ->
            if (range == "bytes=0-32767") Reply(503, byteArrayOf())
            else {
                calls.add(address.host)
                if (address.host == "github.com") Reply(502, byteArrayOf()) else complete
            }
        }.download(request.copy(urls = listOf(github, mirror)))
        assertEquals(listOf("github.com", "gh-proxy.com"), calls)
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun switchesAfterSlowWindowAndResumesOnNextRoute() {
        val calls = mutableListOf<Pair<String, String?>>()
        val file = downloader { address, range ->
            if (range == "bytes=0-32767") {
                if (address.host == "github.com") Reply(503, byteArrayOf()) else complete
            } else {
                calls.add(address.host to range)
                if (address.host == "github.com") suffix else complete.copy(delayPerChunkMs = 8000)
            }
        }.download(request.copy(urls = listOf(github, mirror)))
        assertEquals(listOf("gh-proxy.com" to null, "github.com" to "bytes=4096-"), calls)
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun verySlowManualRouteStopsAndKeepsProgressForRetry() {
        assertThrows(IOException::class.java) {
            downloader { _, _ -> complete.copy(delayPerChunkMs = 7500) }.download(request)
        }
        assertEquals(30_000L, clock.get())
        assertEquals(16384L, tmp.root.listFiles()!!.single().length())
        val file = downloader { _, range ->
            assertEquals("bytes=16384-", range)
            Reply(206, apk.copyOfRange(16384, apk.size), "bytes 16384-65539/65540")
        }.download(request)
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun lastAutomaticRouteAlsoStopsIfExtremelySlow() {
        assertThrows(IOException::class.java) {
            downloader { address, range ->
                if (range != null || address.host == "github.com") Reply(503, byteArrayOf())
                else complete.copy(delayPerChunkMs = 7500)
            }.download(request.copy(urls = listOf(github, mirror)))
        }
        assertEquals(30_000L, clock.get())
        assertEquals(16384L, tmp.root.listFiles()!!.single().length())
    }

    @Test fun rejectsUnrelatedUrlVersionAndPathTraversal() {
        assertThrows(IllegalArgumentException::class.java) { request.copy(urls = listOf("https://example.org/")) }
        assertThrows(IllegalArgumentException::class.java) { request.copy(version = "1.0.1") }
        assertThrows(IllegalArgumentException::class.java) { request.copy(fileName = "../other.apk") }
    }
}
