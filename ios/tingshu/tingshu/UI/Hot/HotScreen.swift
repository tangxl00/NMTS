import SwiftUI

/// 热榜 Tab：喜马拉雅官方热榜（/revision/rank/v3/element）。
/// 一次拉取返回 6 个子榜（精选/人气/热播/飙升/畅销/上新），榜单内按宫格展示。
struct HotScreen: View {
    @State private var boards: [XimalayaRankBoard] = []
    @State private var selected = 0
    @State private var loading = true
    @State private var loadError: String?

    private var current: XimalayaRankBoard? {
        guard boards.indices.contains(selected) else { return boards.first }
        return boards[selected]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !boards.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(boards.enumerated()), id: \.element.id) { idx, board in
                                Button {
                                    selected = idx
                                } label: {
                                    Text(board.title)
                                        .font(.subheadline.weight(selected == idx ? .semibold : .regular))
                                        .foregroundStyle(selected == idx ? Color.white : Color.primary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(
                                            Capsule().fill(selected == idx ? Color.accentColor : Color(.systemGray6))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                }
                content
            }
            .toolbar(.hidden, for: .navigationBar)
            .task { await load() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading && boards.isEmpty {
            Spacer()
            ProgressView()
            Spacer()
        } else if let error = loadError, boards.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Text(error).foregroundStyle(.secondary)
                Button("重试") { Task { await load() } }
                Spacer()
            }
        } else if let board = current, !board.albums.isEmpty {
            ScrollView {
                if !board.subtitle.isEmpty {
                    Text(board.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.bottom, 4)
                }
                BookGrid {
                    ForEach(Array(board.albums.enumerated()), id: \.element.id) { idx, album in
                        NavigationLink { AlbumScreen(album: album) } label: {
                            BookTile(book: album, rank: idx + 1)
                        }
                    }
                }.padding(.horizontal).padding(.bottom, 84)
            }.refreshable { await load() }
        } else {
            ContentUnavailableView(
                "暂无榜单",
                systemImage: "flame",
                description: Text("稍后再试或更换网络")
            )
        }
    }

    private func load() async {
        loading = true
        loadError = nil
        do {
            boards = try await XimalayaAdapter.rankBoards()
            if !boards.indices.contains(selected) { selected = 0 }
        } catch {
            loadError = error.localizedDescription
        }
        loading = false
    }
}
