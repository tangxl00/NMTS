import Foundation
import SwiftData
import SwiftUI

@MainActor
@Observable
final class AppContainer {
    let modelContainer: ModelContainer
    let storageIsTemporary: Bool
    var storageWarning: String?
    let apiClient: APIClient
    let playbackManager: PlaybackManager
    let albumRepository: AlbumRepository
    let sourceRouter: SourceRouter
    let importService: ImportService
    let themeStore: ThemeStore
    let appIconStore: AppIconStore
    let listeningTimeStore: ListeningTimeStore
    let skipSettingsStore: SkipSettingsStore
    let sourceEnabledStore: SourceEnabledStore
    let shelfLayoutStore: ShelfLayoutStore
    let shelfUpdates = ShelfUpdates()

    init() {
        let schema = Schema([
            FavoriteModel.self,
            HistoryModel.self,
            ImportedBookModel.self,
            ImportedChapterModel.self,
        ])
        let storage = Self.loadContainer(schema: schema)
        modelContainer = storage.container
        storageIsTemporary = storage.warning != nil
        storageWarning = storage.warning

        apiClient = APIClient()

        let ctx = modelContainer.mainContext
        albumRepository = AlbumRepository(apiClient: apiClient, modelContext: ctx)
        // build 45 · 反馈 3：悦听有声书（ytysxs）全链摘除——
        // ytysxsCookieStore / YtysxsAdapter 装配删除（KeychainTokenStore
        // 专用链随源一并删除，唯一消费方即悦听验证闭环）。
        let biliAdapter = BiliAdapter()
        let biliSearchApi = BiliSearchApi(adapter: biliAdapter)
        sourceRouter = SourceRouter(
            apiClient: apiClient,
            albumRepository: albumRepository,
            biliAdapter: biliAdapter,
            biliSearchApi: biliSearchApi)
        // P0-1：PlaybackManager 通过 AVAssetResourceLoaderDelegate 接管
        // tingyou-chapter:// 占位 URI，播放时实时向 PlaybackRepository 解析真实直链。
        playbackManager = PlaybackManager(playbackRepository: sourceRouter.playbackRepository)
        playbackManager.queueHistory = { book in
            let src = book.source
            let id = book.albumId
            var query = FetchDescriptor<HistoryModel>(
                predicate: #Predicate { $0.src == src && $0.albumId == id },
                sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
            query.fetchLimit = 1
            guard let item = try? ctx.fetch(query).first else { return nil }
            return HistorySnapshot(item)
        }
        playbackManager.queueLoader = { [sourceRouter] book in
            try await sourceRouter.chapters(src: book.source, albumId: book.albumId, detailPath: book.detailPath)
        }
        // Bug 2：播放历史落库出口接线（起播/切章/5s 节流/暂停 → HistoryModel upsert）
        playbackManager.historyRecorder = albumRepository
        importService = ImportService(modelContext: ctx)

        themeStore = ThemeStore()
        appIconStore = AppIconStore()
        appIconStore.restore()
        listeningTimeStore = ListeningTimeStore()
        skipSettingsStore = SkipSettingsStore()
        sourceEnabledStore = SourceEnabledStore()
        shelfLayoutStore = ShelfLayoutStore()
    }
}

extension EnvironmentValues {
    @Entry var appContainer: AppContainer? = nil
}

extension AppContainer {
    /// A failed migration must keep the original library intact. Temporary mode is visible
    /// to the user and never deletes the legacy or NMTS database to force a fresh install.
    private static func loadContainer(schema: Schema) -> (container: ModelContainer, warning: String?) {
        do {
            return (try NMTSStorage.openLibrary(schema: schema), nil)
        } catch {
            let memoryConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true,
                groupContainer: .none, cloudKitDatabase: .none)
            let temporary = try! ModelContainer(for: schema, configurations: [memoryConfig])
            return (temporary, "本地书架暂时无法打开，原数据已保留且未清除。当前为临时模式，本次更改不会保存；请关闭 App 后重试。")
        }
    }
}

extension View {
    func environment(_ container: AppContainer) -> some View {
        self.environment(\.appContainer, container)
    }
}
