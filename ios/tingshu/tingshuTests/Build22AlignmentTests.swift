import XCTest
import SwiftUI
@testable import tingshu

// MARK: - build 22 · P1 修复：倍速选择写入 Binding（修复前只回调不写 speed）

final class SpeedSheetBindingTests: XCTestCase {

    func testSelectWritesSpeedBindingAndFiresCallback() {
        var current: Float = 1.0
        var callbackValue: Float?
        let sheet = SpeedSheet(
            speed: Binding(get: { current }, set: { current = $0 }),
            onSelect: { callbackValue = $0 })
        sheet.select(2.0)
        // 修复前：speed Binding 的 set 从不被触发（onSelect 被调用但调用点传空闭包）——倍速点了没反应
        XCTAssertEqual(current, 2.0, "select 必须写入 speed Binding")
        XCTAssertEqual(callbackValue, 2.0, "onSelect 回调照常触发（双保险）")
    }

    func testSelectTracksLatestChoice() {
        var current: Float = 1.0
        let sheet = SpeedSheet(
            speed: Binding(get: { current }, set: { current = $0 }),
            onSelect: { _ in })
        sheet.select(1.5)
        sheet.select(0.75)
        XCTAssertEqual(current, 0.75, "连续选择以最后一次为准")
    }
}

// MARK: - build 22 · 对齐安卓：聚合搜索按启用集过滤

/// 假搜索路由：按源返回固定结果 / 抛指定错误，并记录被搜索的源（验证启用集过滤）。
private final class FakeSearcher: SourceSearching, @unchecked Sendable {
    var results: [String: [Album]] = [:]
    var failures: [String: Error] = [:]
    /// build 24：每源延迟（并行化测试用；并行下 searchedSources 完成顺序不定）
    var delayNanos: UInt64 = 0
    private let lock = NSLock()
    private(set) var searchedSources: [String] = []

    func search(src: String, keyword: String) async throws -> [Album] {
        if delayNanos > 0 { try? await Task.sleep(nanoseconds: delayNanos) }
        lock.lock()
        defer { lock.unlock() }
        searchedSources.append(src)
        if let error = failures[src] { throw error }
        return results[src] ?? []
    }

    /// build 35（测试编译修复）：searchedSources 为 private(set)，
    /// 测试方法外部 removeAll() 是 setter 访问被拒（CI test.log build 34）；
    /// 以同一锁保护的复位方法保留「二次搜索前清空」语义。
    func resetSearchLog() {
        lock.lock()
        defer { lock.unlock() }
        searchedSources.removeAll()
    }
}

final class AggregateSearchTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "agg-search-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func makeStore() -> SourceEnabledStore {
        SourceEnabledStore(defaults: defaults)
    }

    private func album(_ id: Int64, _ title: String, src: String) -> Album {
        Album(albumId: id, title: title, author: nil, teller: nil, coverUrl: nil, intro: nil,
              category: nil, categoryId: nil, type: nil, typeId: nil, status: nil,
              chapterCount: nil, updatedAt: nil, playCount: nil, available: true,
              source: src, detailPath: "/\(id)")
    }

    /// 聚合只搜启用源（关一个源少一个源的结果），且顺序 = searchSources 固定序。
    /// 关掉 B 站后，其余六源参与聚合。
    func testAggregatesOnlyEnabledSourcesInFixedOrder() async {
        let store = makeStore()
        // v2.8.3（牛马听书）：searchSources 仅喜马拉雅FM；旧源开关操作保留无害。

        let searcher = FakeSearcher()
        searcher.results = [
            SourceRegistry.XIMALAYA_FM: [album(12, "喜马拉雅FM书", src: SourceRegistry.XIMALAYA_FM)],
        ]

        let outcome = await AggregateSearcher(searcher: searcher, enabledStore: store)
            .search(keyword: "书")

        let expected: [String] = [SourceRegistry.XIMALAYA_FM]
        XCTAssertEqual(Set(searcher.searchedSources), Set(expected),
                       "参与集合 = searchSources 启用集；清单外旧源不参与")
        XCTAssertEqual(searcher.searchedSources.count, 1, "每个启用源恰好搜索一次")
        XCTAssertEqual(outcome.searchedSources, expected,
                       "outcome.searchedSources 仍为固定序（结果组装以固定序进行）")
        XCTAssertEqual(outcome.albums.map(\.title), ["喜马拉雅FM书"],
                       "结果按固定序拼接")
        XCTAssertTrue(outcome.failedSourceNames.isEmpty)
        XCTAssertFalse(outcome.allFailed)
    }

    /// build 24（P2-2 · 性能）：并行化后结果仍按固定序拼接，且最坏耗时 ≈ 最慢单源
    /// 而非逐源求和。各源各延迟 0.2s（3 源串行和 = 0.6s，并行预期 ≈ 0.2s + 调度开销），
    /// 断言总耗时 < 0.55s（给 CI 调度抖动留 2 倍最慢单源余量）。
    /// v2.0.2：悦听重新接入（2→3 源）。
    func testParallelSearchKeepsFixedOrderAndOverlapsInTime() async {
        let store = makeStore() // 默认全启用
        let searcher = FakeSearcher()
        searcher.delayNanos = 200_000_000
        searcher.results = [
            SourceRegistry.XIMALAYA_FM: [album(12, "喜马拉雅FM书", src: SourceRegistry.XIMALAYA_FM)],
        ]

        let start = Date()
        let outcome = await AggregateSearcher(searcher: searcher, enabledStore: store)
            .search(keyword: "书")
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(outcome.albums.map(\.title), ["喜马拉雅FM书"],
                       "并行化后结果仍按 searchSources 固定序拼接")
        XCTAssertEqual(outcome.searchedSources, SourceEnabledStore.searchSources)
        XCTAssertLessThan(elapsed, 0.55,
                          "并行总耗时应 ≈ 最慢单源（0.2s）而非串行求和（0.6s）；实测 \(elapsed)s")
    }

    /// 关一个源后，该源的结果从聚合中消失（启用开关真正控制搜索范围）。
    /// v2.0.2：悦听重新接入（3 源），关 B站后剩听友 + 悦听。
    func testDisablingSourceRemovesItsResults() async {
        let store = makeStore()
        let searcher = FakeSearcher()
        searcher.results = [
            SourceRegistry.XIMALAYA_FM: [album(1, "a", src: SourceRegistry.XIMALAYA_FM)],
        ]

        let before = await AggregateSearcher(searcher: searcher, enabledStore: store).search(keyword: "k")
        XCTAssertEqual(before.albums.count, 1)

        store.setEnabled(SourceRegistry.XIMALAYA_FM, false)
        searcher.resetSearchLog()
        let after = await AggregateSearcher(searcher: searcher, enabledStore: store).search(keyword: "k")
        XCTAssertEqual(after.albums.count, 0, "关闭唯一音源后结果清空")
        XCTAssertEqual(after.albums.map(\.title), [])
    }

    /// 单源失败不拖垮整体：失败源名如实透出。
    /// build 45：悦听下架，失败源样本改用 BILI（显示名「B站」）。
    func testFailedSourceSurfacedNotFatal() async {
        let store = makeStore()
        let searcher = FakeSearcher()
        // v2.8.3（牛马听书）：单源版语义——唯一源失败时失败名透出且 allFailed。
        searcher.failures[SourceRegistry.XIMALAYA_FM] = URLError(.badServerResponse)

        let outcome = await AggregateSearcher(searcher: searcher, enabledStore: store)
            .search(keyword: "书")

        XCTAssertEqual(outcome.albums.map(\.title), [], "唯一源失败后无结果")
        XCTAssertEqual(outcome.failedSourceNames, ["喜马拉雅FM"], "失败源显示名如实透出")
        XCTAssertTrue(outcome.allFailed, "全部参与的源失败 → allFailed")
    }

    /// build 38 · 反馈 1：ting59（59听书网）下架——Ting59AntibotException 类型随
    /// Ting59Adapter 整体删除，testTing59AntibotSurfacedWithAnnotation 一并移除。
    /// build 45 · 反馈 3：悦听下架——AntibotException 类型随 YtysxsAdapter 整体删除，
    /// testAntibotKeywordPropagated 一并移除（AggregateSearchOutcome.antibotKeyword
    /// 字段同轮摘除）。
    ///
    /// 全部参与源失败才 allFailed（对齐安卓 anySuccess 语义）。
    /// 听友FM网站已从搜索聚合移除——关 B站后剩听友 + 悦听 + 儿童 + 蜻蜓，四者都失败才 allFailed。
    func testAllFailedOnlyWhenEverySourceFailed() async {
        let store = makeStore()
        let searcher = FakeSearcher()
        searcher.failures[SourceRegistry.XIMALAYA_FM] = URLError(.timedOut)

        let outcome = await AggregateSearcher(searcher: searcher, enabledStore: store)
            .search(keyword: "k")
        XCTAssertTrue(outcome.allFailed, "全部参与的源失败 → allFailed")
        XCTAssertEqual(Set(outcome.failedSourceNames), Set(["喜马拉雅FM"]))
    }

    /// v2.8.3（牛马听书）：searchSources 固定清单仅喜马拉雅FM；旧源常量/适配器保留。
    func testSearchSourcesFixedOrderExcludesImport() {
        XCTAssertEqual(SourceEnabledStore.searchSources, [SourceRegistry.XIMALAYA_FM])
        XCTAssertFalse(SourceEnabledStore.searchSources.contains(SourceRegistry.WUYU_QINGTING),
                       "唔语蜻蜓源不参与搜索")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains(SourceRegistry.QINGTING),
                       "旧蜻蜓源已移出搜索清单")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains("yitingshu"),
                       "易听书已下架（v2.0.1），不得参与搜索聚合")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains(SourceRegistry.IMPORT),
                       "导入不参与搜索聚合")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains("ting15"), "听十五已下架")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains("mekui"), "书音FM 已下架")
        XCTAssertFalse(SourceEnabledStore.searchSources.contains("ting59"), "59听书网已下架")
    }
}

// MARK: - build 22 · 对齐安卓：至少保留一个启用源

final class SourceEnabledStoreGuardTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!
    private var store: SourceEnabledStore!

    override func setUp() {
        super.setUp()
        suiteName = "src-guard-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        store = SourceEnabledStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        store = nil
        super.tearDown()
    }

    /// 关到只剩一个搜索源后，关闭最后一个被拒绝（状态不变）。
    /// 须关掉 B站、悦听、儿童、蜻蜓、喜马拉雅与荔枝才到「最后一个」边界（听友FM网站已移出清单）。
    func testLastEnabledSourceCannotBeDisabled() {
        // 全新 suite：搜索清单默认全开（7 源）
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.BILI, false))
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.YTYSXS, false))
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.QINGTING, false))
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.XM_RSS, false))
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.LIZHI_RSS, false))
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.TINGYOU_WEB, false))
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.CHILDREN, false))
        XCTAssertEqual(store.enabledSearchSources(), [SourceRegistry.TINGYOU])

        // 关最后一个：拒绝
        XCTAssertFalse(store.setEnabledGuarded(SourceRegistry.TINGYOU, false),
                       "关闭最后一个启用的搜索源必须被拒绝")
        XCTAssertTrue(store.isEnabled(SourceRegistry.TINGYOU), "拒绝后状态不变（仍启用）")
    }

    /// 拒绝后重新打开其他源、再关上一个源：允许（保护只针对「最后一个」）。
    func testClosingPreviousSourceAllowedAfterReEnable() {
        store.setEnabledGuarded(SourceRegistry.BILI, false)
        store.setEnabledGuarded(SourceRegistry.YTYSXS, false)
        store.setEnabledGuarded(SourceRegistry.QINGTING, false)
        store.setEnabledGuarded(SourceRegistry.XM_RSS, false)
        store.setEnabledGuarded(SourceRegistry.LIZHI_RSS, false)
        store.setEnabledGuarded(SourceRegistry.TINGYOU_WEB, false)
        store.setEnabledGuarded(SourceRegistry.CHILDREN, false)
        XCTAssertFalse(store.setEnabledGuarded(SourceRegistry.TINGYOU, false)) // 最后一个，拒绝

        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.BILI, true), "重新启用B站允许")
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.TINGYOU, false), "有了其他启用源后，关闭听友允许")
        XCTAssertEqual(store.enabledSearchSources(), [SourceRegistry.BILI])
    }

    /// 导入源不受「至少一个」保护（不参与搜索聚合，可自由开关）。
    func testImportToggleNotGuarded() {
        store.setEnabledGuarded(SourceRegistry.BILI, false)
        store.setEnabledGuarded(SourceRegistry.YTYSXS, false)
        store.setEnabledGuarded(SourceRegistry.QINGTING, false)
        store.setEnabledGuarded(SourceRegistry.XM_RSS, false)
        store.setEnabledGuarded(SourceRegistry.LIZHI_RSS, false)
        store.setEnabledGuarded(SourceRegistry.TINGYOU_WEB, false)
        store.setEnabledGuarded(SourceRegistry.CHILDREN, false)
        // 搜索清单 7 源；关掉其余 6 个搜索源后只剩 tingyou，导入仍可自由关闭
        XCTAssertTrue(store.setEnabledGuarded(SourceRegistry.IMPORT, false),
                     "导入不受最后源保护")
        XCTAssertFalse(store.isEnabled(SourceRegistry.IMPORT))
        // 且导入的开关状态不影响 enabledSearchSources
        XCTAssertEqual(store.enabledSearchSources(), [SourceRegistry.TINGYOU])
    }

    /// toggleSource 翻转语义与定向守卫一致。
    func testToggleSourceFlips() {
        XCTAssertTrue(store.isEnabled(SourceRegistry.BILI))
        XCTAssertTrue(store.toggleSource(SourceRegistry.BILI))
        XCTAssertFalse(store.isEnabled(SourceRegistry.BILI))
        XCTAssertTrue(store.toggleSource(SourceRegistry.BILI))
        XCTAssertTrue(store.isEnabled(SourceRegistry.BILI))
    }
}
