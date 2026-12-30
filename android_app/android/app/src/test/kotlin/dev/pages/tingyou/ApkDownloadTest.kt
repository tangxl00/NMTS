package dev.pages.tingyou

import java.io.ByteArrayInputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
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
    private val backup = "https://gh-proxy.org/$github"
    private val apk = byteArrayOf(0x50, 0x4b, 3, 4) + ByteArray(65536) { it.toByte() }
    private val digest = MessageDigest.getInstance("SHA-256").digest(apk).joinToString("") { "%02x".format(it) }
    private val request = ApkRequest("1.0.0", listOf(github), apk.size.toLong(), digest)
    private val complete = Reply(200, apk)
    private val interrupted = Reply(200, apk.copyOf(4096), length = apk.size)
    private val suffix = Reply(206, apk.copyOfRange(4096, apk.size), "bytes 4096-65539/65540")

    @Test fun installedUpdateCleanupIsScopedAndKeepsPendingVersions() {
        val dir = tmp.newFolder("updates")
        fun key(version: String) = "$version-65540-$digest"
        val installed = key("2.9.3")
        val pending = key("2.10.0")
        val remove = listOf(
            "$installed-tingyou-update-2.9.3.apk", "$installed.part.apk",
            "$installed.full.part.apk", "2.8.9-null-null-tingyou-update.apk",
            "2.9.2-65540-null-tingyou-android-release.apk"
        )
        val keep = listOf(
            "$pending-tingyou-update-2.10.0.apk", "$pending.part.apk",
            "$installed-tingyou-update-2.10.0.apk", "$installed-foreign.apk",
            "episode.mp3", "2.9.3-not-an-update.apk"
        )
        val folder = dir.resolve("$installed-tingyou-update.apk").apply { mkdir() }
        val outside = tmp.newFile("$installed.part.apk")
        (remove + keep).forEach { dir.resolve(it).writeText("data") }
        ApkDownload.cleanupInstalled(dir, "unknown")
        ApkDownload.cleanupInstalled(dir, "2.7.8")
        assertTrue((remove + keep).all { dir.resolve(it).isFile })
        repeat(2) { ApkDownload.cleanupInstalled(dir, "2.9.3") }
        assertTrue(remove.none { dir.resolve(it).exists() })
        assertTrue(keep.all { dir.resolve(it).isFile })
        assertTrue(folder.isDirectory && outside.isFile)
    }

    private data class Reply(
        val status: Int,
        val body: ByteArray,
        val range: String? = null,
        val length: Int = body.size,
        val delayPerChunkMs: Long = 0L,
        val disconnectAt: Int? = null,
    )

    private val clock = AtomicLong()

    private fun downloader(signed: Boolean = true, reply: (URL, String?) -> Reply) =
        ApkDownload(tmp.root, { _, version -> signed && version == "1.0.0" },
            nowMs = clock::get, backoff = {}, open = { address ->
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
                        if (response.disconnectAt == pos) throw IOException("Unexpected end of stream")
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
                when (range) {
                    null, "bytes=0-65539" -> interrupted
                    "bytes=4096-65539" -> Reply(404, byteArrayOf())
                    else -> error("Unexpected range: $range")
                }
            }.download(req)
        }
    }

    @Test fun resumesAcrossRestartsAndReusesVerifiedFile() {
        interrupt()
        val file = downloader { _, range ->
            assertEquals("bytes=4096-65539", range)
            suffix
        }.download(request)
        assertArrayEquals(apk, file.readBytes())
        assertEquals(file, downloader { _, _ -> error("Unexpected network call") }.download(request))
    }

    @Test fun fullResponseToRangeReplacesPrefix() {
        interrupt()
        val file = downloader { _, range ->
            assertEquals("bytes=4096-65539", range)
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
            assertEquals("bytes=0-65539", range)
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
            assertEquals(listOf("bytes=4096-65539", null), ranges)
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
                when {
                    host == "github.com" -> suffix
                    range == "bytes=0-65539" -> interrupted
                    else -> Reply(404, byteArrayOf())
                }
            }
        }.download(request.copy(urls = listOf(github, mirror)))
        assertEquals(listOf("gh-proxy.com" to "bytes=0-65539", "gh-proxy.com" to "bytes=4096-65539",
            "github.com" to "bytes=4096-65539"), calls)
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun failedProbesFallBackToOriginalOrder() {
        val calls = mutableListOf<String>()
        val file = downloader { address, range ->
            if (range == "bytes=0-32767") Reply(503, byteArrayOf())
            else {
                calls.add(address.host)
                if (address.host == "github.com") Reply(403, byteArrayOf()) else complete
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
        assertEquals(listOf("gh-proxy.com" to "bytes=0-65539", "github.com" to "bytes=4096-65539"), calls)
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun verySlowManualRouteStopsAndKeepsProgressForRetry() {
        assertThrows(IOException::class.java) {
            downloader { _, _ -> complete.copy(delayPerChunkMs = 7500) }.download(request)
        }
        assertEquals(30_000L, clock.get())
        assertEquals(16384L, tmp.root.listFiles()!!.single().length())
        val file = downloader { _, range ->
            assertEquals("bytes=16384-65539", range)
            Reply(206, apk.copyOfRange(16384, apk.size), "bytes 16384-65539/65540")
        }.download(request)
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun lastAutomaticRouteAlsoStopsIfExtremelySlow() {
        assertThrows(IOException::class.java) {
            downloader { address, range ->
                if (range == "bytes=0-32767" || address.host == "github.com") Reply(503, byteArrayOf())
                else complete.copy(delayPerChunkMs = 7500)
            }.download(request.copy(urls = listOf(github, mirror)))
        }
        assertEquals(30_000L, clock.get())
        assertEquals(16384L, tmp.root.listFiles()!!.single().length())
    }

    private fun section(data: ByteArray, header: String): Reply {
        val (start, end) = header.removePrefix("bytes=").split("-").map(String::toInt)
        return Reply(206, data.copyOfRange(start, end + 1), "bytes $start-$end/${data.size}")
    }

    @Test fun halvesFailedChunksGrowsFastOnesAndClampsTheTail() {
        val data = apk + ByteArray(2 * 1024 * 1024) { it.toByte() }
        val hash = MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
        val ranges = mutableListOf<String>()
        val file = downloader { address, range ->
            assertEquals("gh-proxy.org", address.host)
            ranges.add(requireNotNull(range))
            when (ranges.size) {
                2 -> throw SocketTimeoutException()
                3 -> Reply(503, byteArrayOf())
                else -> section(data, range)
            }
        }.download(request.copy(urls = listOf(backup), size = data.size.toLong(), sha256 = hash))
        assertEquals(listOf("bytes=0-262143", "bytes=262144-786431", "bytes=262144-524287",
            "bytes=262144-393215", "bytes=393216-524287", "bytes=524288-786431",
            "bytes=786432-1310719", "bytes=1310720-${data.lastIndex}"), ranges)
        assertArrayEquals(data, file.readBytes())
    }

    @Test fun backupIsNotProbedAndContinuesAfterBoundedRetriesOnPrimaryRoutes() {
        val calls = mutableListOf<Pair<String, String?>>()
        val probes = java.util.concurrent.ConcurrentLinkedQueue<String>()
        val file = downloader { address, range ->
            if (range == "bytes=0-32767") {
                probes.add(address.host)
                Reply(403, byteArrayOf())
            } else {
                calls.add(address.host to range)
                when (address.host) {
                    "github.com" -> if (calls.size == 1) interrupted else throw SocketTimeoutException()
                    "gh-proxy.org" -> suffix
                    else -> Reply(404, byteArrayOf())
                }
            }
        }.download(request.copy(urls = listOf(backup, github, mirror, "https://ghproxy.net/$github")))
        assertEquals(setOf("github.com", "gh-proxy.com", "ghproxy.net"), probes.toSet())
        assertEquals(listOf("github.com", "github.com", "github.com", "gh-proxy.com", "ghproxy.net",
            "gh-proxy.org"), calls.map { it.first })
        assertTrue(calls.drop(1).all { it.second == "bytes=4096-65539" })
        assertArrayEquals(apk, file.readBytes())
    }

    @Test fun droppedPartialBodyRetriesFromActualFileLengthAndChecksFinalHash() {
        val data = apk + ByteArray(320 * 1024) { it.toByte() }
        val hash = MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
        val req = request.copy(size = data.size.toLong(), sha256 = hash)
        val ranges = mutableListOf<String>()
        fun runDownload() = downloader { _, range ->
            ranges.add(requireNotNull(range))
            val response = section(data, range)
            if (ranges.size == 1) response.copy(disconnectAt = 128 * 1024) else response
        }.download(req)
        val file = runDownload()
        assertEquals(listOf("bytes=0-262143", "bytes=131072-262143", "bytes=262144-393215",
            "bytes=393216-393219"), ranges)
        assertArrayEquals(data, file.readBytes())
        assertTrue(file.delete())
        ranges.clear()
        data[9000] = (data[9000] + 1).toByte()
        assertThrows(IOException::class.java) { runDownload() }
        assertTrue(tmp.root.listFiles()!!.isEmpty())
    }

    @Test fun slowSuccessfulChunkShrinksNextRequest() {
        val data = apk + ByteArray(400 * 1024)
        val hash = MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
        val ranges = mutableListOf<String>()
        val file = downloader { _, range ->
            ranges.add(requireNotNull(range))
            section(data, range).copy(delayPerChunkMs = if (ranges.size == 1) 75L else 0L)
        }.download(request.copy(size = data.size.toLong(), sha256 = hash))
        assertEquals("bytes=262144-393215", ranges[1])
        assertArrayEquals(data, file.readBytes())
    }

    @Test fun brokenFullResponseDoesNotDestroyExistingProgress() {
        interrupt()
        val file = downloader { address, range ->
            assertEquals("bytes=4096-65539", range)
            if (address.host == "gh-proxy.org") suffix else interrupted
        }.download(request.copy(urls = listOf(github, backup)))
        assertArrayEquals(apk, file.readBytes())
        assertEquals(listOf(file), tmp.root.listFiles()!!.toList())
    }

    @Test fun rejectsUnrelatedUrlVersionAndPathTraversal() {
        assertThrows(IllegalArgumentException::class.java) { request.copy(urls = listOf("https://example.org/")) }
        assertThrows(IllegalArgumentException::class.java) { request.copy(version = "1.0.1") }
        assertThrows(IllegalArgumentException::class.java) { request.copy(fileName = "../other.apk") }
    }
}
