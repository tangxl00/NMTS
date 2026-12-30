/// 只在内存中保留本次打开应用后点章的耗时，不记录书名、章节、地址或时间戳。
struct ChapterStartupHistory {
    private var samples: [String: [Int64]] = [:]
    private(set) var lastWasCached = false

    mutating func record(source: String, elapsedMs: Int64, cached: Bool) {
        lastWasCached = cached
        guard !cached else { return }
        samples[source] = Array(((samples[source] ?? []) + [elapsedMs]).suffix(5))
    }

    func summary(for source: String) -> (medianMs: Int64, count: Int)? {
        guard let times = samples[source]?.sorted(), !times.isEmpty else { return nil }
        let mid = times.count / 2
        let lower = times[(times.count - 1) / 2]
        return (lower + (times[mid] - lower) / 2, times.count)
    }
}
