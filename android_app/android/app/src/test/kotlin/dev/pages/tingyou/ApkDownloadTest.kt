package dev.pages.tingyou

import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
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
    )

    private fun downloader(signed: Boolean = true, reply: (URL, String?) -> Reply) =
        ApkDownload(tmp.root, { _, version -> signed && version == "1.0.0" }, open = { address ->
            object : HttpURLConnection(address) {
                private val response by lazy { reply(address, getRequestProperty("Range")) }
                override fun getResponseCode() = response.status
                override fun getHeaderField(name: String?) = when (name) {
                    "Content-Range" -> response.range
                    "Content-Length" -> response.length.toString()
                    else -> null
                }
                override fun getInputStream() = response.body.inputStream()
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

    @Test fun rejectsUnrelatedUrlVersionAndPathTraversal() {
        assertThrows(IllegalArgumentException::class.java) { request.copy(urls = listOf("https://example.org/")) }
        assertThrows(IllegalArgumentException::class.java) { request.copy(version = "1.0.1") }
        assertThrows(IllegalArgumentException::class.java) { request.copy(fileName = "../other.apk") }
    }
}
