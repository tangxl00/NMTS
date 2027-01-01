#if DEBUG
import Foundation

/// 仅 GitHub UI 测试使用的目录元数据；Release 不编译，不写书架、不播放媒体。
struct NMTSDiscoveryFixture: DiscoverDataLoading {
    static var isEnabled: Bool {
        NMTSCloud.isOfflineUITest && ProcessInfo.processInfo.environment["NMTS_UI_TEST_DISCOVERY_FIXTURE"] == "1"
    }
    func loadRank(section: String, page: Int) async throws -> PagedResult<Album> {
        PagedResult(items: [], hasMore: false)
    }
    func discoverCategory(src: String, categoryId: String, page: Int) async throws -> (albums: [Album], hasMore: Bool) {
        // 保留异步请求边界，UI 测试也能覆盖切换分类时的加载生命周期。
        try await Task.sleep(nanoseconds: 80_000_000)
        let parts = categoryId.split(separator: "|").map(String.init)
        guard let id = parts.first.flatMap(Int.init), let category = XimalayaCatalog.find(id) else {
            throw URLError(.unsupportedURL)
        }
        let label = parts.count > 1 ? parts[1] : category.name
        return ((1...9).map { index in
            Album(albumId: Int64(category.id * 100 + index), title: "\(label) · \(index)",
                author: nil, teller: "CI 目录示例", coverUrl: nil, intro: nil, category: category.name,
                categoryId: category.id, type: nil, typeId: nil, status: 0, chapterCount: 20,
                updatedAt: nil, playCount: nil, available: true, source: src, detailPath: nil)
        }, false)
    }
}
#endif
