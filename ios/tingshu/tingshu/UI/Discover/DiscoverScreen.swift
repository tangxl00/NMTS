import SwiftUI
import UIKit
import SwiftData

/// 发现页（build 22 · 对齐安卓 v1.3.3；v1.4.1 音源整合改造）：
/// 浏览区支持音源选择（听友FM 主源 + B站 + 59听书网，后两者受「我的→音源管理」开关控制），
/// 选中音源后分类 chips 与书籍列表切换为该源数据；点书经 NavigationLink 直达
/// AlbumScreen（章节即载、点章即播），无任何导入/预览中间页。
/// 「哪些源参与搜索」仍由「我的→音源管理」开关控制（AggregateSearcher）。
/// build 48 · 需求 2：分类折叠面板已删——横向分类标签栏常驻（音源切换联动）。
/// build 48 · 需求 1：历史搜索区改为「聚焦才显示 + 全量换行显示」——截断
/// 分支（≤8 条自然高度 / >8 条 ScrollView 160pt）删除，聚焦判定隔离在叶子视图。
/// 搜索框：聚合全部启用音源（AggregateSearcher，与搜索页同一套逻辑）。
struct DiscoverScreen: View {
    @Environment(\.appContainer) private var appContainer
    @State private var viewModel = DiscoverViewModel()
    /// 默认有声书；格式 "3" 或 "3|文学"，顶部分类始终可见。
    @State private var selectedCategoryId = "3"
    @ScaledMetric(relativeTo: .body) private var categoryMenuHeight: CGFloat = 58
    @FocusState private var searchFieldFocused: Bool
    @State private var keyword = ""
    @State private var searchMode = false
    @Query private var favorites: [FavoriteModel]
    @Query private var listened: [HistoryModel]
    @State private var searchRevision = UUID()
    @State private var submitted = ""
    @State private var lastOpenedGroup: String?
    @State private var lastOpenedEdition: String?
    @State private var openedOrder: [String: Int] = [:]
    private func retrySources() {
        guard let container = appContainer, !isSearching else { return }
        let revision = searchRevision
        let searcher = AggregateSearcher(searcher: container.sourceRouter, enabledStore: container.sourceEnabledStore)
        let targets = searcher.enabledSources.filter { failedSources.contains(SourceRegistry.displayName(src: $0)) }
        let text = submitted
        isSearching = true
        Task { @MainActor in
            let outcome = await searcher.search(keyword: text, limitingTo: Set(targets))
            guard revision == searchRevision else { return }
            searchResults.append(contentsOf: outcome.albums)
            failedSources = outcome.failedSourceNames
            isSearching = false
        }
    }
    @State private var searchResults: [Album] = []
    @State private var isSearching = false
    @State private var searchError: String?
    /// 逐源容错搜索——失败源收集并如实提示，不拖垮整体。
    @State private var failedSources: [String] = []

    /// 发现页搜索框同步写入搜索历史
    private let historyStore = SearchHistoryStore()
    /// 发现页搜索历史（页内变更即时刷新）
    @State private var history: [String] = []

    let onOpenAlbum: (Int64) -> Void
    let onOpenPlayer: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Search bar
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    // build 48 · 需求 1：搜索框抽为叶子视图——焦点态的「读」收敛
                    // 到 DiscoverSearchField / DiscoverHistoryGate 两个叶子内，
                    // DiscoverScreen.body 自身不读 searchFieldFocused：
                    // 焦点翻转只重渲染叶子，不波及书库 List 的行激活
                    //（build 41 真机回归根因：全 body 重渲染丢弃行导航激活）。
                    DiscoverSearchField(
                        keyword: $keyword,
                        focused: $searchFieldFocused,
                        onSubmit: { performSearch() }
                    )
                    if !keyword.isEmpty {
                        Button(action: {
                            searchRevision = UUID()
                            keyword = ""
                            submitted = ""
                            lastOpenedGroup = nil
                            lastOpenedEdition = nil
                            openedOrder = [:]
                            searchMode = false
                            searchResults = []
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 18)
                // build 46 · 反馈 2（布局）：搜索栏内外纵向 padding 8 → 4——
                // 压缩「发现」大标题与搜索栏、搜索栏与历史区之间的留白
                //（真机反馈：搜索框整体上移、压缩顶部空白）。
                // v2.0.1 · 需求 3：搜索框留白与间距放大 1.5 倍（4→6 / 12→18 / 圆角 10→14）
                .padding(.vertical, 6)
                .background(Color(.systemGray6))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal)
                .padding(.vertical, 6)
                // build 45 · 反馈 4：此前的「搜索栏容器 simultaneousGesture +
                // 间距区 onTapGesture」两处局部收焦挂载已删除——全局收键盘改走
                // window 级 UIKit recognizer（GlobalKeyboardDismiss，
                // cancelsTouchesInView=false 不吞事件），不再需要局部挂载。

                // build 41 · 反馈 ① 注释（build 43 更新；build 45 全局化）：
                // 容器级 tap 手势被 build 42 CI 六用例证伪（杀死 List 行
                // NavigationLink 激活）。build 45 起收焦不再依赖任何局部手势：
                // ① List 滚动收焦：scrollDismissesKeyboard(.immediately)（保留）；
                // ② 全局点空白收焦：window 级 UITapGestureRecognizer +
                //    endEditing（cancelsTouchesInView=false，不吞行点击事件）；
                // ③ 行点击：导航 push 本身收键盘（iOS 默认行为，无需代码）。
                if searchMode && !keyword.isEmpty {
                    searchResultsContent
                } else {
                    // build 48 · 需求 1：历史搜索区「点击才显示」——仅当搜索框
                    // 聚焦且未输入关键词时挂载（失焦/输入中/搜索结果态均不显示、
                    // 不占位）。挂载条件读在 DiscoverHistoryGate 叶子内，
                    // 主视图 body 不读焦点态（build 41 教训：焦点翻转引发的
                    // 重渲染必须局限在叶子，不能波及书库行导航激活）。
                    DiscoverHistoryGate(
                        focused: $searchFieldFocused,
                        keywordIsEmpty: keyword.isEmpty,
                        content: historySection
                    )
                    libraryContent
                }
            }
            .navigationDestination(for: EditionGroup.self) { group in
                Group {
                    if group.books.count > 1 {
                        editionList(group.books)
                    } else {
                        AlbumScreen(album: group.first)
                    }
                }
                .onAppear {
                    // 原始搜索列表保留在导航栈中。后到的书追加到列表末尾。
                    lastOpenedGroup = group.id
                    let visible = EditionGroup.results(searchResults, matching: submitted, preserving: openedOrder)
                    openedOrder = Dictionary(uniqueKeysWithValues: visible.enumerated().map { ($0.element.id, $0.offset) })
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                history = historyStore.all
            }
        }
        // v1.4.2 · 悦听安全验证迁移 → build 45 · 反馈 3：悦听（ytysxs）全链摘除——
        // verifyHint / verify sheet / AntibotException 闭环整体删除
        //（不再有反爬验证源，存量悦听书播放走 describePlaybackError 提示）。
    }

    // MARK: - 搜索历史（build 27：发现页可达展示）

    /// 「最近搜索」区块（build 36 · 反馈 3 返修）：条目改为不滚动的自适应换行
    /// 胶囊 chip 流式排布（LazyVGrid adaptive，一行放不下自动折到下一行）——
    /// 点 chip 主体直接填入并搜索、尾部 xmark 单条删除、一键清空保留；
    /// 交互不变，仅纵向列表 → 多行自适应排布。
    @ViewBuilder
    private var historySection: some View {
        if !history.isEmpty {
            // build 44 · 反馈 4（历史搜索「依旧被截断」）→ build 45 · 反馈 2 返修：
            // b44 把 chip 文字改成 fixedSize(horizontal: false, vertical: true)
            //（允许宽度任意压缩）+ 去 lineLimit——LazyVGrid adaptive(minimum: 44)
            // 顺势把 chip 压到 44pt 单字宽，逐字竖排、模糊不可读（真机 b44 截图，
            // b44 自引入回归）。
            // build 45 修复：对齐 SearchScreen.historySection 的既有线上形态
            //（build 36 以来无截断/无竖排投诉）：Text lineLimit(1) + chip 整体
            // .fixedSize()——chip 报告完整固有宽度（长词单行完整显示不截断，
            // b44 反馈 4 的诉求保留），grid 列宽自适应、一行放不下整颗 chip
            // 折到下一行（多行流式排布，b44 反馈 4 的另一半诉求保留）。
            // build 48 · 需求 1（历史搜索全面显示）：删除 b47 的「≤8 条自然高度
            // / >8 条 ScrollView 160pt 限高」截断分支——历史条目无论多少一律
            // 全量换行显示（chip 流式排布自增高，不截断、不出现内嵌滚动）。
            historyList
        }
    }

    /// 历史区内容（标题行 + chip 流式网格）——build 47 从 ScrollView 拆出、
    /// build 48 起为全量渲染的唯一实现（截断分支已删）。
    private var historyList: some View {
        // build 44 · 反馈 4（历史搜索「依旧被截断」）→ build 45 · 反馈 2 返修：
        // b44 把 chip 文字改成 fixedSize(horizontal: false, vertical: true)
        //（允许宽度任意压缩）+ 去 lineLimit——LazyVGrid adaptive(minimum: 44)
        // 顺势把 chip 压到 44pt 单字宽，逐字竖排、模糊不可读（真机 b44 截图，
        // b44 自引入回归）。
        // build 45 修复：对齐 SearchScreen.historySection 的既有线上形态
        //（build 36 以来无截断/无竖排投诉）：Text lineLimit(1) + chip 整体
        // .fixedSize()——chip 报告完整固有宽度（长词单行完整显示不截断，
        // b44 反馈 4 的诉求保留），grid 列宽自适应、一行放不下整颗 chip
        // 折到下一行（多行流式排布，b44 反馈 4 的另一半诉求保留）。
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("最近搜索")
                    .font(.subheadline.bold())
                Spacer()
                Button("清空") {
                    historyStore.clear()
                    history = []
                }
                .font(.caption)
            }
            // build 49 · 问题 2（历史搜索词条重叠）：LazyVGrid adaptive 等宽列
            // → FlowLayout 流式布局。根因：adaptive 列宽按「可用宽 ÷ (44+8)」
            // 等宽切列（~53pt/列），chip 带 .fixedSize() 报告完整固有宽度
            //（「凡人修仙传」~130pt），超出列宽即以列锚点溢出渲染——相邻列
            // chip 横向叠压（真机取证：两颗词条叠进同一胶囊、只露一个删除钮）。
            // FlowLayout 逐 chip 按固有宽度累进放置，折行由累进坐标唯一决定，
            // 数学上不可能重叠；水平 8 / 垂直 6 对齐原 LazyVGrid 的列距行距。
            // chip 自身形态（lineLimit(1) + 整体 .fixedSize() 横排）不变——
            // b44 竖排回归防线（Build45FeedbackTests 守卫）继续生效。
            FlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                ForEach(history, id: \.self) { kw in
                    // chip 主体点选 = 填入并直接搜索；尾部 xmark 独立按钮 = 单条删除
                    HStack(spacing: 4) {
                        Button {
                            keyword = kw
                            performSearch()
                        } label: {
                            Text(kw)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.pressable)
                        Button {
                            historyStore.remove(kw)
                            history = historyStore.all
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Color(.systemGray3))
                                .font(.caption)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color(.systemGray5)))
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal)
        // build 47：纵向 padding 4——历史区与搜索栏之间、历史区与书库分类栏
        // 之间各 4pt，合计 8pt ≤16pt（标准列表分区级间距）。
        .padding(.vertical, 4)
    }

    /// 按当前选中的喜马拉雅分类加载第一页。
    private func loadCurrent() async {
        guard !selectedCategoryId.isEmpty else { return }
        await viewModel.load(target: .category(src: SourceRegistry.XIMALAYA_FM, categoryId: selectedCategoryId))
    }

    /// 顶部菜单与三级筛选共用分类标识，例如 "3" 或 "3|文学"。
    private func openCategory(_ id: Int, sub: String? = nil) {
        selectedCategoryId = (sub?.isEmpty == false) ? "\(id)|\(sub!)" : "\(id)"
    }

    @ViewBuilder
    private var failedSourceFooter: some View {
        if isSearching {
            ProgressView().frame(maxWidth: .infinity)
        } else if !failedSources.isEmpty {
            HStack {
                Text("\(failedSources.joined(separator: "、"))暂不可用")
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("重试失败音源") { retrySources() }.buttonStyle(.borderless)
            }
            .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private var searchResultsContent: some View {
        if isSearching && searchResults.isEmpty {
            Spacer()
            ProgressView()
            Spacer()
        } else if let error = searchError, searchResults.isEmpty {
            Spacer()
            VStack(spacing: 12) {
                Text("暂时无法搜索").font(.headline)
                Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重新搜索") { performSearch() }.buttonStyle(.bordered)
            }
            .padding(.horizontal)
            Spacer()
        } else if searchResults.isEmpty {
            Spacer()
            Text("没有找到「\(submitted)」相关的有声书").foregroundStyle(.secondary)
            Spacer()
            failedSourceFooter.padding(.horizontal).padding(.bottom, 72)
        } else {
            let groups = EditionGroup.results(searchResults, matching: submitted, preserving: openedOrder)
            List {
                ForEach(Array(groups.enumerated()), id: \.element.id) { idx, group in
                    NavigationLink(value: group) {
                        resultLabel(group.first, versions: group.books.count)
                    }
                    .accessibilityIdentifier("discover_search_row_\(idx)")
                    .listRowBackground(selectionBackground(lastOpenedGroup == group.id))
                }
                failedSourceFooter
            }
            .id(searchRevision)
            .listStyle(.plain)
            .contentMargins(.bottom, 72, for: .scrollContent)
            .scrollDismissesKeyboard(.immediately)
        }
    }

    private func selectionBackground(_ selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(selected ? Color.accentColor.opacity(0.09) : Color.clear)
            .padding(.horizontal, 8)
    }

    private func editionList(_ books: [Album]) -> some View {
        List(books, id: \.listeningKey) { book in
            NavigationLink {
                AlbumScreen(album: book)
                    .onAppear { lastOpenedEdition = book.listeningKey }
            } label: {
                resultLabel(book)
            }
            .accessibilityIdentifier("discover_edition_\(book.listeningKey)")
            .listRowBackground(selectionBackground(lastOpenedEdition == book.listeningKey))
        }
        .listStyle(.plain)
        .contentMargins(.bottom, 72, for: .scrollContent)
        .navigationTitle("选择版本")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func resultLabel(_ book: Album, versions: Int = 1) -> some View {
        DiscoverResultLabel(
            book: book,
            versions: versions,
            favorite: favorites.contains { $0.src == book.source && $0.albumId == book.albumId },
            listened: listened.contains { $0.src == book.source && $0.albumId == book.albumId }
        )
    }

    private var libraryContent: some View {
        let parts = selectedCategoryId.split(separator: "|", maxSplits: 1).map(String.init)
        let categoryID = Int(parts.first ?? "3") ?? 3
        let category = XimalayaCatalog.find(categoryID)
        let subValue = parts.count > 1 ? parts[1] : ""
        let subName = category?.subs.first(where: { $0.value == subValue })?.name ?? "全部"
        return VStack(spacing: 0) {
            GeometryReader { geometry in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                    ForEach(XimalayaCatalog.discoveryCategories) { item in
                        let tint = discoveryMenuColor(item.id)
                        Menu {
                            Button { openCategory(item.id) } label: {
                                if categoryID == item.id && subValue.isEmpty {
                                    Label("全部", systemImage: "checkmark")
                                } else {
                                    Text("全部")
                                }
                            }
                            .accessibilityIdentifier("ximalaya_subcategory_\(item.id)_all")
                            ForEach(item.subs, id: \.value) { sub in
                                Button { openCategory(item.id, sub: sub.value) } label: {
                                    if categoryID == item.id && subValue == sub.value {
                                        Label(sub.name, systemImage: "checkmark")
                                    } else {
                                        Text(sub.name)
                                    }
                                }
                                .accessibilityIdentifier("ximalaya_subcategory_\(item.id)_\(sub.value)")
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(categoryID == item.id && !subValue.isEmpty ? subName : item.name)
                                    .font(.body)
                                    .fontWeight(categoryID == item.id ? .semibold : .regular)
                                Image(systemName: "chevron.down")
                                    .font(.footnote)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(tint.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(tint.opacity(categoryID == item.id ? 0.5 : 0.3), lineWidth: 0.5)
                            )
                            .foregroundStyle(tint)
                            .contentShape(Rectangle())
                        }
                        .fixedSize()
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("ximalaya_category_\(item.id)")
                        .accessibilityLabel(categoryID == item.id && !subValue.isEmpty ? subName : item.name)
                        .accessibilityValue(categoryID == item.id ? subName : "全部")
                        .accessibilityAddTraits(categoryID == item.id ? .isSelected : [])
                    }
                    }
                    // 窄屏横滑，宽屏仍与朝夕发现页一样整组居中。
                    .frame(minWidth: max(0, geometry.size.width - 32), alignment: .center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .accessibilityIdentifier("discover_category_tabs")
            }
            .frame(height: categoryMenuHeight)
            Divider().padding(.bottom, 8)
            if let error = viewModel.loadError, viewModel.albums.isEmpty {
                ContentUnavailableView {
                    Label("暂时无法加载", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { Task { await loadCurrent() } }
                }
            } else if viewModel.albums.isEmpty {
                if viewModel.isLoading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("暂无内容", systemImage: "books.vertical", description: Text("点击上方分类选择其他内容"))
                }
            } else {
                ScrollView {
                    if let error = viewModel.loadError {
                        HStack(alignment: .top, spacing: 12) {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Button("重试") { Task { await loadCurrent() } }
                                .font(.footnote)
                        }.padding(.horizontal, 16).padding(.bottom, 8)
                    }
                    BookGrid {
                        ForEach(Array(viewModel.albums.enumerated()), id: \.element.id) { idx, album in
                            NavigationLink { AlbumScreen(album: album) } label: { BookTile(book: album) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("discover_album_row_\(idx)")
                        }
                    }.padding(.horizontal, 16)
                    if viewModel.loadMoreFailed {
                        Button("加载更多失败，点此重试") { Task { await viewModel.loadMore() } }
                            .font(.footnote).padding()
                    } else if viewModel.hasMore {
                        ProgressView().padding().onAppear { Task { await viewModel.loadMore() } }
                    }
                    Color.clear.frame(height: 72)
                }
                .id(selectedCategoryId)
                .accessibilityIdentifier("discover_books_grid")
                .refreshable { await loadCurrent() }
                .scrollDismissesKeyboard(.immediately)
            }
        }
        .task(id: selectedCategoryId) {
            #if DEBUG
            if NMTSDiscoveryFixture.isEnabled {
                viewModel.attach(loader: NMTSDiscoveryFixture(), cache: nil)
            }
            #endif
            if let container = appContainer {
                viewModel.attach(apiClient: container.apiClient, sourceRouter: container.sourceRouter)
            }
            // 分类切换会取消此 .task；独立请求由 ViewModel 排队与丢弃旧响应，
            // 避免 SwiftUI 取消传播使刚选中的分类停留在空白或加载中。
            let requestedCategory = selectedCategoryId
            Task {
                await viewModel.load(target: .category(
                    src: SourceRegistry.XIMALAYA_FM, categoryId: requestedCategory))
            }
        }
    }

    private func discoveryMenuColor(_ id: Int) -> Color {
        let colors: [Color] = [.teal, .purple, .orange, .blue, .teal]
        let index = XimalayaCatalog.discoveryCategories.firstIndex(where: { $0.id == id }) ?? 0
        return colors[index % colors.count]
    }
    /// build 41 · 收焦实现（build 43 沿用）：UIKit resignFirstResponder 零重渲染。
    /// build 45 · 反馈 4：五处局部挂载全删后已无调用点，方法一并移除——
    /// 全局收焦走 GlobalKeyboardDismiss（window 级 endEditing）。

    /// build 22 · 对齐安卓：聚合搜索读 SourceEnabledStore 启用集（与搜索页同一套 AggregateSearcher）。
    private func performSearch() {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
        guard let container = appContainer else { return }

        submitted = kw
        lastOpenedGroup = nil
        lastOpenedEdition = nil
        openedOrder = [:]
        searchMode = true
        isSearching = true
        searchError = nil
        failedSources = []
        searchResults = []
        historyStore.add(kw)
        history = historyStore.all

        let revision = UUID()
        searchRevision = revision
        // build 27（闪退修复）：Task 闭包内直接改 @State 属非主线程改状态（未定义行为，
        // 录屏中验证流程触发崩溃疑似此因）——显式 @MainActor 隔离整块搜索状态更新。
        Task { @MainActor in
            guard revision == searchRevision else { return }
            let searcher = AggregateSearcher(
                searcher: container.sourceRouter,
                enabledStore: container.sourceEnabledStore)
            if searcher.enabledSources.isEmpty {
                searchResults = []
                failedSources = []
                isSearching = false
                searchError = "暂无可用音源"
                return
            }
            // build 51 · P1-1（质检必修）：增量回填——先到的源先上屏
            let outcome = await searcher.search(keyword: kw) { partial in
                guard revision == searchRevision else { return }
                searchResults = partial.albums
                failedSources = partial.failedSourceNames
            }
            guard revision == searchRevision else { return }
            searchResults = outcome.albums
            failedSources = outcome.failedSourceNames
            isSearching = false
            if outcome.allFailed {
                searchError = "所有已启用的音源均不可用"
            }
        }
    }

    // MARK: - build 48 · 需求 1：焦点态隔离叶子视图

    /// 搜索框叶子视图（焦点态绑定收口点）。
    ///
    /// build 41 真机回归：@FocusState 状态翻转触发 DiscoverScreen 全 body
    /// 重渲染，丢弃进行中的 NavigationLink 行激活（点书无反应）。b48 需求
    /// 明确要求「聚焦才显示历史区」，故保留 @FocusState，但把焦点态的读写
    /// 全部隔离在本视图与 DiscoverHistoryGate 两个叶子内——DiscoverScreen.body
    /// 只写不读焦点态，焦点翻转的重渲染范围止于叶子，不波及书库行激活。
    private struct DiscoverSearchField: View {
        @Binding var keyword: String
        @FocusState.Binding var focused: Bool
        let onSubmit: () -> Void

        var body: some View {
            TextField("搜索书名 / 作者 / 主播", text: $keyword)
                .submitLabel(.search)
                // build 42 · 任务一：XCUITest 点击探针（DiscoverNavigationUITests 定位用）
                .accessibilityIdentifier("discover_search_field")
                // build 48 · 需求 1：聚焦态绑定——仅驱动历史搜索区显隐；
                // 收焦动作本身仍走全局 window 级 recognizer，不由此处驱动。
                .focused($focused)
                .onSubmit {
                    onSubmit()
                }
        }
    }

    /// 历史搜索区显隐门卫（叶子视图 · 焦点读隔离）。
    ///
    /// 仅「聚焦 && 关键词为空」渲染历史内容，否则完全不渲染（不占位）。
    /// 焦点态以 FocusState.Binding 下传——只有本视图读焦点，主视图不读。
    private struct DiscoverHistoryGate<Content: View>: View {
        @FocusState.Binding var focused: Bool
        let keywordIsEmpty: Bool
        let content: Content

        var body: some View {
            if focused && keywordIsEmpty {
                content
            }
        }
    }
}

struct EditionGroup: Identifiable, Hashable {
    let id: String
    let first: Album
    var books: [Album]

    static func results(_ albums: [Album], matching keyword: String,
                        preserving order: [String: Int] = [:]) -> [EditionGroup] {
        func score(_ book: Album) -> Int {
            if book.title == keyword { return 4 }
            if book.title.contains(keyword) { return 3 }
            if book.author == keyword { return 2 }
            if book.teller == keyword { return 1 }
            return 0
        }
        let ranked = make(albums.sorted { score($0) > score($1) })
        guard !order.isEmpty else { return ranked }
        return ranked.sorted { (order[$0.id] ?? Int.max) < (order[$1.id] ?? Int.max) }
    }

    static func make(_ albums: [Album]) -> [EditionGroup] {
        var result: [EditionGroup] = []
        var indices: [String: Int] = [:]
        var seen: Set<String> = []
        for book in albums where seen.insert(book.listeningKey).inserted {
            let title = book.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let author = (book.author ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let unknown = title.isEmpty || ["", "未知", "未知作者", "佚名", "无"].contains(author)
            let key = unknown ? "id:" + book.listeningKey : "work:\(title.count):\(title):\(author)"
            if let n = indices[key] {
                result[n].books.append(book)
            } else {
                indices[key] = result.count
                result.append(EditionGroup(id: key, first: book, books: [book]))
            }
        }
        return result
    }
}

private struct DiscoverResultLabel: View {
    let book: Album
    let versions: Int
    let favorite: Bool
    let listened: Bool

    private var narrator: String? {
        [book.teller, book.author]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private var details: String {
        var parts = [SourceRegistry.displayName(src: book.source)]
        if let count = book.chapterCount { parts.append("\(count) 集") }
        if book.status == 0 { parts.append("已完结") }
        if book.source == SourceRegistry.YTYSXS, let views = book.playCount, views > 0 {
            parts.append("\(views) 次浏览")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: book.coverUrl, size: 70, source: book.source)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).font(.body.weight(.semibold)).lineLimit(2)
                if let narrator {
                    Text(narrator).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if versions > 1 {
                badge("\(versions) 个版本", color: .accentColor)
            } else if favorite || listened {
                VStack(spacing: 4) {
                    if favorite { badge("已收藏", color: .secondary) }
                    if listened { badge("听过", color: .secondary) }
                }
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            .lineLimit(2)
            .layoutPriority(1)
    }
}

#if DEBUG
#Preview("搜索结果") {
    List {
        DiscoverResultLabel(
            book: FavoriteModel(src: "tingyou", albumId: 1, title: "长安夜行录",
                                teller: "林间有声", chapterCount: 167).toAlbum(),
            versions: 1, favorite: true, listened: true
        )
        DiscoverResultLabel(
            book: FavoriteModel(src: "qingting", albumId: 2, title: "长安旧梦",
                                author: "星河", chapterCount: 96).toAlbum(),
            versions: 3, favorite: false, listened: false
        )
    }
    .listStyle(.plain)
}
#endif

struct AlbumRow: View {
    let album: Album
    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: album.coverUrl, size: 70, source: album.source)
            VStack(alignment: .leading, spacing: 4) {
                Text(album.title).lineLimit(2).font(.subheadline)
                if let author = album.author {
                    Text(author).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }
                Text([SourceRegistry.displayName(src: album.source), album.teller ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                if let count = album.chapterCount {
                    Text("\(count)集").font(.caption2).foregroundStyle(.secondary)
                }
                // v2.5.5：悦听热度榜显示站点浏览量。
                if album.source == SourceRegistry.YTYSXS, let views = album.playCount, views > 0 {
                    Text("\(views)次浏览").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }
}
