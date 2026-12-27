package dev.pages.tingyou

import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Callable
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

internal data class ApkRequest(
    val version: String,
    val urls: List<String>,
    val size: Long?,
    val sha256: String?,
    val fileName: String = "tingyou-update.apk",
) {
    init {
        require(Regex("""[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}""").matches(version))
        val github = "https://github.com/tangxl00/tingshu/releases/download/v$version/tingyou-android-release.apk"
        val allowed = setOf(github, "https://gh-proxy.com/$github", "https://ghproxy.net/$github")
        require(urls.isNotEmpty() && urls.size <= 3 && urls.all { it in allowed })
        require(size == null || size in 1L..MAX_BYTES)
        require(sha256 == null || Regex("[0-9a-f]{64}").matches(sha256))
        require(Regex("""[A-Za-z0-9_-][A-Za-z0-9_.-]{0,90}\.apk""").matches(fileName))
    }

    companion object {
        const val MAX_BYTES = 256L * 1024 * 1024
    }
}

/** All local files live under the app's private cache, served by FileProvider. */
internal class ApkDownload(
    private val dir: File,
    private val validPackage: (File, String) -> Boolean,
    private val open: (URL) -> HttpURLConnection = { it.openConnection() as HttpURLConnection },
    private val nowMs: () -> Long = { System.nanoTime() / 1_000_000L },
) {
    companion object {
        private const val SAMPLE = 32 * 1024
        private const val SLOW_WINDOW = 8000L
        private const val MIN_BYTES_PER_SECOND = 24 * 1024L
        private const val LAST_ROUTE_WINDOW = 30_000L
        private const val LAST_ROUTE_MIN_BYTES_PER_SECOND = 4 * 1024L
        private val probes = Executors.newFixedThreadPool(3) { job ->
            Thread(job, "apk-probe").apply { isDaemon = true }
        }
        private val zipHeader = byteArrayOf(0x50, 0x4b, 3, 4)
        private val range = Regex("""bytes ([0-9]+)-([0-9]+)/([0-9]+)""")

        fun sha256(file: File): String {
            val hash = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { stream ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val count = stream.read(buffer)
                    if (count < 0) break
                    hash.update(buffer, 0, count)
                }
            }
            return hash.digest().joinToString("") { "%02x".format(it) }
        }
    }

    /** A failed probe is not a reason to exclude a route from full downloads. */
    private fun ranked(request: ApkRequest): List<String> {
        if (request.urls.size == 1) return request.urls
        val tasks = request.urls.map { url ->
            Callable {
                val start = nowMs()
                val bytes = minOf(SAMPLE.toLong(), request.size ?: SAMPLE.toLong()).toInt()
                connection(url, "bytes=0-${bytes - 1}", true) { conn ->
                    if (conn.responseCode == 206) {
                        val (from, to, total) = contentRange(conn)
                        checkIO(from == 0L && to == bytes - 1L && (request.size == null || total == request.size))
                    } else checkIO(conn.responseCode == 200)
                    val buffer = ByteArray(bytes)
                    conn.inputStream.use { input ->
                        var count = 0
                        while (count < bytes) {
                            checkIO(!Thread.currentThread().isInterrupted && nowMs() - start < 4000)
                            val n = input.read(buffer, count, bytes - count)
                            checkIO(n > 0)
                            count += n
                        }
                    }
                    checkIO(buffer.size >= 4 && buffer.copyOf(4).contentEquals(zipHeader))
                }
                url
            }
        }
        // invokeAny cancels outstanding probes once a valid sample arrives.
        val winner = try {
            probes.invokeAny(tasks, 4, TimeUnit.SECONDS)
        } catch (_: ExecutionException) {
            return request.urls
        } catch (_: TimeoutException) {
            return request.urls
        }
        return listOf(winner) + request.urls.filterNot { it == winner }
    }

    private fun checkIO(ok: Boolean) {
        if (!ok) throw IOException("Invalid or stalled APK response")
    }

    private fun connection(
        url: String, requestedRange: String?, probe: Boolean, use: (HttpURLConnection) -> Unit,
    ) {
        var next = URL(url)
        repeat(6) {
            checkIO(!Thread.currentThread().isInterrupted)
            checkIO(next.protocol == "https" && next.userInfo == null && next.port in listOf(-1, 443))
            val conn = open(next)
            try {
                conn.instanceFollowRedirects = false
                conn.useCaches = false
                conn.connectTimeout = if (probe) 2500 else 6000
                conn.readTimeout = if (probe) 2500 else 10000
                conn.setRequestProperty("Accept-Encoding", "identity")
                if (requestedRange != null) conn.setRequestProperty("Range", requestedRange)
                if (conn.responseCode in listOf(301, 302, 303, 307, 308)) {
                    next = URL(next, conn.getHeaderField("Location") ?: throw IOException("Missing redirect"))
                } else {
                    checkIO(conn.contentEncoding == null || conn.contentEncoding.equals("identity", true))
                    use(conn)
                    return
                }
            } finally {
                conn.disconnect()
            }
        }
        throw IOException("Too many APK redirects")
    }

    private fun contentRange(conn: HttpURLConnection): Triple<Long, Long, Long> {
        val values = range.matchEntire(conn.getHeaderField("Content-Range").orEmpty())?.groupValues
            ?: throw IOException("Missing Content-Range")
        val numbers = values.drop(1).map { it.toLongOrNull() ?: throw IOException("Bad Content-Range") }
        return Triple(numbers[0], numbers[1], numbers[2])
    }

    private class InvalidResume : IOException()

    /** A 200 response to Range is a fresh file, never a suffix. */
    private fun transfer(req: ApkRequest, url: String, part: File, offset: Long, canSwitch: Boolean) {
        val requestedRange = if (offset > 0) "bytes=$offset-" else null
        connection(url, requestedRange, false) { conn ->
            val append = conn.responseCode == 206
            if (offset > 0 && conn.responseCode == 416) throw InvalidResume()
            val start = if (append) offset else 0L
            val declared = conn.getHeaderField("Content-Length")?.toLongOrNull()
            if (append) {
                checkIO(offset > 0)
                val (from, to, total) = try {
                    contentRange(conn)
                } catch (_: IOException) {
                    throw InvalidResume()
                }
                if (from != offset || total != req.size || to != total - 1 ||
                    (declared != null && declared != total - offset)) throw InvalidResume()
            } else checkIO(conn.responseCode == 200)
            if (declared != null) checkIO(declared in 1L..ApkRequest.MAX_BYTES &&
                (req.size == null || req.size - start == declared))
            val expected = req.size ?: declared ?: throw IOException("No length for APK")
            val buffer = ByteArray(32 * 1024)
            // A connection trickling bytes can evade readTimeout indefinitely.
            // Give the last (or manually selected) route more time before allowing a retry.
            val windowMs = if (canSwitch) SLOW_WINDOW else LAST_ROUTE_WINDOW
            val minRate = if (canSwitch) MIN_BYTES_PER_SECOND else LAST_ROUTE_MIN_BYTES_PER_SECOND
            var written = start
            var window = nowMs()
            var windowBytes = 0L
            conn.inputStream.buffered().use { input ->
                if (!append) {
                    input.mark(4)
                    checkIO(zipHeader.all { input.read() == it.toInt() })
                    input.reset()
                }
                java.io.FileOutputStream(part, append).use { output ->
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        checkIO(written + count <= expected)
                        output.write(buffer, 0, count)
                        written += count
                        windowBytes += count
                        val now = nowMs()
                        val elapsed = now - window
                        if (elapsed >= windowMs && written < expected) {
                            if (windowBytes * 1000 < minRate * elapsed) {
                                throw IOException("Slow APK connection")
                            }
                            window = now
                            windowBytes = 0L
                        }
                    }
                }
            }
            checkIO(written == expected)
        }
    }

    fun download(request: ApkRequest): File {
        checkIO(dir.isDirectory || dir.mkdirs())
        val resumable = request.size != null && request.sha256 != null
        val key = "${request.version}-${request.size}-${request.sha256}"
        val part = File(dir, "$key.part.apk")
        val ready = File(dir, "$key-${request.fileName}")
        fun verified(file: File) = file.isFile &&
            (request.size == null || file.length() == request.size) &&
            (request.sha256 == null || sha256(file) == request.sha256) &&
            validPackage(file, request.version)
        if (request.sha256 != null && verified(ready)) return ready
        if (ready.exists()) checkIO(ready.delete())
        // Process death may leave a complete download just before the final rename.
        if (resumable && verified(part)) {
            checkIO(part.renameTo(ready))
            return ready
        }
        if (part.exists() && (!resumable || part.length() >= request.size!!)) checkIO(part.delete())

        val candidates = ranked(request)
        for ((index, url) in candidates.withIndex()) {
            // A failed hash after resuming may indicate a bad prefix from another route.
            // Retry this route from zero before moving on.
            while (true) {
                val offset = if (resumable) part.length() else 0L
                try {
                    transfer(request, url, part, offset, index < candidates.lastIndex)
                    if (verified(part)) {
                        checkIO(part.renameTo(ready))
                        return ready
                    }
                    checkIO(part.delete())
                    if (offset == 0L) break
                } catch (_: InvalidResume) {
                    // Only raised for a nonzero offset. The next request is a full GET.
                    checkIO(part.delete())
                } catch (_: IOException) {
                    if (part.exists() && (!resumable || part.length() >= request.size!!)) {
                        checkIO(part.delete())
                    }
                    break
                }
            }
        }
        throw IOException("No usable APK download")
    }
}
