/// 只在内存中保留本次打开应用后点章的耗时，不记录书名、章节、地址或时间戳。
struct ChapterStartupHistory {
    private var samples: [String: [Int64]] = [:]
    private(set) var lastWasCached = false
    private(set) var lastAddressMs: Int64?

    mutating func record(source: String, elapsedMs: Int64, cached: Bool, addressMs: Int64? = nil) {
        lastWasCached = cached
        lastAddressMs = cached ? nil : addressMs.flatMap { $0 >= 0 && $0 <= elapsedMs ? $0 : nil }
        guard !cached else { return }
        samples[source] = Array(((samples[source] ?? []) + [elapsedMs]).suffix(5))
    }

    func summary(for source: String) -> (medianMs: Int64, count: Int)? {
        guard let times = samples[source]?.sorted(), !times.isEmpty else { return nil }
        let mid = times.count / 2
        let lower = times[(times.count - 1) / 2]
        return (lower + (times[mid] - lower) / 2, times.count)
    }

    /// 分源中位数之差，与模拟器的逐轮配对统计口径不同。
    var medianDifferenceMs: Int64? {
        guard let b = summary(for: SourceRegistry.BILI), b.count >= 3,
              let t = summary(for: SourceRegistry.TINGYOU), t.count >= 3 else { return nil }
        return b.medianMs - t.medianMs
    }
}
