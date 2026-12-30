package dev.pages.tingyou

import java.io.EOFException
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.SocketException
import java.net.SocketTimeoutException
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
        val allowed = setOf(github, "https://gh-proxy.com/$github", "https://ghproxy.net/$github", BACKUP + github)
        require(urls.isNotEmpty() && urls.distinct().size == urls.size && allowed.containsAll(urls))
        require(size == null || size in 1L..MAX_BYTES)
        require(sha256 == null || Regex("[0-9a-f]{64}").matches(sha256))
        require(Regex("""[A-Za-z0-9_-][A-Za-z0-9_.-]{0,90}\.apk""").matches(fileName))
    }

    companion object {
        const val BACKUP = "https://gh-proxy.org/"
        const val MAX_BYTES = 256L * 1024 * 1024
    }
}

/** All local files live under the app's private cache, served by FileProvider. */
internal class ApkDownload(
    private val dir: File,
    private val validPackage: (File, String) -> Boolean,
    private val open: (URL) -> HttpURLConnection = { it.openConnection() as HttpURLConnection },
    private val nowMs: () -> Long = { System.nanoTime() / 1_000_000L },
    private val backoff: (Long) -> Unit = Thread::sleep,
) {
    companion object {
        private const val MIN_CHUNK = 64 * 1024L
        private const val INITIAL_CHUNK = 256 * 1024L
        private const val MAX_CHUNK = 1024 * 1024L
        private const val MAX_RETRIES = 2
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
        private val versionPattern = Regex("""[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}""")
        private val cacheName = Regex(
            """($versionPattern)-(?:null|[1-9][0-9]{0,8})-(?:null|[0-9a-f]{64})""" +
                """(?:(?:\.full)?\.part\.apk|-tingyou-(?:update(?:-\1)?|android-release)\.apk)"""
        )

        /** Run on the same worker as download/install. Never remove a pending newer APK. */
        fun cleanupInstalled(dir: File, installed: String) {
            if (!versionPattern.matches(installed) || !dir.isDirectory) return
            val current = installed.split('.').map(String::toInt)
            for (file in dir.listFiles().orEmpty()) {
                val version = cacheName.matchEntire(file.name)?.groupValues?.get(1) ?: continue
                val parts = version.split('.').map(String::toInt)
                val first = parts.indices.firstOrNull { parts[it] != current[it] }
                if (first != null && parts[first] > current[first]) continue
                if (file.isFile) file.delete()
            }
        }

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
        val (backup, primary) = request.urls.partition { it.startsWith(ApkRequest.BACKUP) }
        val ordered = primary + backup
        if (primary.size <= 1) return ordered
        val tasks = primary.map { url ->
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
            return ordered
        } catch (_: TimeoutException) {
            return ordered
        }
        return listOf(winner) + ordered.filterNot { it == winner }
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

    private class TemporaryFailure(cause: IOException? = null) : IOException(cause)

    private class ChunkWindow {
        var bytes = INITIAL_CHUNK
            private set
        var retries = 0
            private set

        fun retry(): Boolean {
            if (retries >= MAX_RETRIES) return false
            bytes = maxOf(MIN_CHUNK, bytes / 2)
            retries++
            return true
        }

        fun received(elapsedMs: Long) {
            bytes = when {
                elapsedMs >= 4000 -> maxOf(MIN_CHUNK, bytes / 2)
                elapsedMs <= 1500 && retries == 0 -> minOf(MAX_CHUNK, bytes * 2)
                else -> bytes
            }
            retries = 0
        }
    }

    /** A 200 response to Range is a fresh file, never a suffix. */
    private fun transfer(
        req: ApkRequest, url: String, part: File, whole: File, offset: Long, end: Long?, canSwitch: Boolean,
    ): File {
        var target = part
        connection(url, end?.let { "bytes=$offset-$it" }, false) { conn ->
            val status = conn.responseCode
            if (status in listOf(408, 500, 502, 503, 504)) throw TemporaryFailure()
            if (end != null && status == 416) throw InvalidResume()
            val partial = status == 206
            val declared = conn.getHeaderField("Content-Length")?.let {
                it.toLongOrNull() ?: throw IOException("Bad APK length")
            }
            val expected: Long
            if (partial) {
                if (end == null) throw IOException("Unsolicited range")
                val (from, to, total) = try {
                    contentRange(conn)
                } catch (_: IOException) {
                    throw InvalidResume()
                }
                if (from != offset || total != req.size || to != end ||
                    (declared != null && declared != end + 1 - offset)) throw InvalidResume()
                expected = end + 1
            } else {
                checkIO(status == 200 && conn.getHeaderField("Content-Range") == null)
                expected = req.size ?: declared ?: throw IOException("No length for APK")
                checkIO(expected in 1L..ApkRequest.MAX_BYTES && (declared == null || declared == expected))
                // Keep a good prefix until an independent full response has passed verification.
                if (offset > 0) target = whole
            }
            val append = partial && offset > 0
            val start = if (append) offset else 0L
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
                java.io.FileOutputStream(target, append).use { output ->
                    while (true) {
                        checkIO(!Thread.currentThread().isInterrupted)
                        // Some Android transports report a mid-stream disconnect as a plain IOException.
                        val count = try {
                            input.read(buffer)
                        } catch (e: IOException) {
                            throw TemporaryFailure(e)
                        }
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
            if (written != expected) throw EOFException("Truncated APK")
        }
        return target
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

        val whole = File(dir, "$key.full.part.apk")
        if (whole.exists()) checkIO(whole.delete())
        val candidates = ranked(request)
        val retryWhole = mutableListOf<String>()
        for ((index, url) in candidates.withIndex()) {
            val resumed = part.length() > 0L
            val window = ChunkWindow()
            while (true) {
                val offset = if (resumable) part.length() else 0L
                val end = if (resumable) minOf(offset + window.bytes, request.size!!) - 1 else null
                val started = nowMs()
                try {
                    val file = transfer(request, url, part, whole, offset, end, index < candidates.lastIndex)
                    if (resumable && file.length() < request.size!!) {
                        checkIO(file == part && part.length() == end!! + 1)
                        window.received(nowMs() - started)
                        continue
                    }
                    if (verified(file)) {
                        checkIO(file.renameTo(ready))
                        if (file == whole) part.delete()
                        return ready
                    }
                    if (file == part) {
                        checkIO(part.delete())
                        if (resumed) retryWhole.add(url)
                    }
                    break
                } catch (_: InvalidResume) {
                    // Preserve the prefix for the next route before trying a plain GET.
                    retryWhole.add(url)
                    break
                } catch (e: IOException) {
                    if (part.exists() && (!resumable || part.length() >= request.size!!)) {
                        checkIO(part.delete())
                        break
                    }
                    val transient = e is TemporaryFailure || e is EOFException ||
                        e is SocketTimeoutException || e is SocketException
                    if (!resumable || !transient || Thread.currentThread().isInterrupted || !window.retry()) break
                    backoff(150L * window.retries)
                } finally {
                    if (whole.exists()) checkIO(whole.delete())
                }
            }
        }
        for ((index, url) in retryWhole.withIndex()) {
            try {
                transfer(request, url, whole, whole, 0L, null, index < retryWhole.lastIndex)
                if (verified(whole)) {
                    checkIO(whole.renameTo(ready))
                    part.delete()
                    return ready
                }
            } catch (_: IOException) {
                // Each incompatible server gets only one full request.
            } finally {
                if (whole.exists()) checkIO(whole.delete())
            }
        }
        throw IOException("No usable APK download")
    }
}
