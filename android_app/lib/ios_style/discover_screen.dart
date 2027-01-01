import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'album_screen.dart';
import 'discover_cache.dart';
import 'listening.dart';
import 'models.dart';
import 'recommendation_service.dart';
import 'source_registry.dart';
import 'source_router.dart';
import 'storage.dart';
import 'widgets.dart';
import 'ximalaya_catalog.dart';

/// 发现页：喜马拉雅分类宫格（5 组 28 分类）为首页；点分类进入二级筛选与专辑列表。
/// 搜索走聚合搜索（当前仅 ximalaya_fm 一个音源）。
class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({super.key});

  @override
  State<DiscoverScreen> createState() => DiscoverScreenState();
}

class DiscoverScreenState extends State<DiscoverScreen> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();

  /// 当前分类，空串表示宫格首页；格式 "3" 或 "3|文学"（| 后为二级 classification 值）。
  String _category = '';

  List<AppAlbum> _albums = const [];
  bool _loading = false;
  bool _hasMore = false;
  int _currentPage = 1;
  String? _error;

  int request = 0;
  String keyword = '';

  void focusSearch() {
    _exitSearch();
    _focus.requestFocus();
  }

  bool _searchMode = false;
  List<AppAlbum> _results = const [];
  List<String> _failedSources = [];
  bool _searching = false;
  String? _searchError;
  int _searchSession = 0;
  Map<Object, int> _openedOrder = const {};

  /// 首屏失败自动重试标记——每轮用户触发的加载只自动重发一次。
  bool _autoRetried = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 仅连接级瞬时故障可自动重试；业务错误（未知音源/解析失败）直达 UI。
  static bool _retryable(Object e) {
    final text = e.toString().toLowerCase();
    return text.contains('timeout') ||
        text.contains('socket') ||
        text.contains('connection') ||
        text.contains('tls') ||
        text.contains('handshake') ||
        text.contains('network') ||
        text.contains('cancel') ||
        text.contains('dioexception') ||
        text.contains('bad url') ||
        text.contains('badurl');
  }

  String get _cacheKey => '${SourceRegistry.ximalayaFm}|$_category';

  int _loadGeneration = 0;

  Future<void> _load({bool refresh = true, bool autoRetry = false}) async {
    if (_category.isEmpty) return;
    if (!refresh && _loading) return;
    final gen = ++_loadGeneration;
    final cacheKey = _cacheKey;
    if (refresh) {
      final fresh =
          DiscoverCache.instance.peekFresh(cacheKey) ??
          await DiscoverCache.instance.loadFresh(cacheKey);
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        _loading = true;
        _error = null;
        _albums = fresh;
      });
    } else {
      setState(() => _loading = true);
    }
    try {
      final router = context.read<SourceRouter>();
      final page = refresh ? 1 : _currentPage + 1;
      final result = await router.discoverCategory(
        SourceRegistry.ximalayaFm,
        _category,
        page: page,
      );
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        if (refresh) {
          _albums = result.items;
        } else {
          final seen = _albums.map((a) => a.albumId).toSet();
          _albums = [
            ..._albums,
            ...result.items.where((a) => !seen.contains(a.albumId)),
          ];
        }
        _currentPage = page;
        _hasMore = result.hasMore;
        _loading = false;
        _autoRetried = false;
      });
      if (page <= DiscoverCache.maxPages && _albums.isNotEmpty) {
        await DiscoverCache.instance.save(cacheKey, _albums);
      }
    } catch (e) {
      if (!mounted || gen != _loadGeneration) return;
      if (refresh && !_autoRetried && !autoRetry && _retryable(e)) {
        _autoRetried = true;
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (!mounted || gen != _loadGeneration) return;
        await _load(autoRetry: true);
        return;
      }
      final stale = await DiscoverCache.instance.load(cacheKey);
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        final text = '$e'.toLowerCase();
        _error = (text.contains('bad url') || text.contains('badurl'))
            ? '网络异常，请重试或切换网络'
            : '$e';
        if (_albums.isEmpty && stale.isNotEmpty) _albums = stale;
        _loading = false;
      });
    }
  }

  /// 进入某分类（可选二级分类值），加载其专辑列表。
  void _openCategory(int id, {String? sub}) {
    final next = (sub == null || sub.isEmpty) ? '$id' : '$id|$sub';
    request++;
    _focus.unfocus();
    setState(() {
      _category = next;
      _albums = const [];
      _error = null;
      _hasMore = false;
      _currentPage = 1;
      _loading = false;
      _autoRetried = false;
      _searchMode = false;
      _searchError = null;
      _searching = false;
      _results = const [];
      _failedSources = [];
    });
    _load();
  }

  /// 返回分类宫格首页。
  void _backToGrid() {
    _loadGeneration++;
    setState(() {
      _category = '';
      _albums = const [];
      _error = null;
      _loading = false;
      _hasMore = false;
      _currentPage = 1;
    });
  }

  Future<void> _search({bool retry = false}) async {
    final word = retry ? keyword : _controller.text.trim();
    if (word.isEmpty) return;
    final op = ++request;
    final store = context.read<LocalStore>();
    final router = context.read<SourceRouter>();
    final targets = SourceRegistry.visible(store.enabledSearchSources())
        .where(
          (s) =>
              !retry || _failedSources.contains(SourceRegistry.displayName(s)),
        )
        .toList();
    final previous = retry ? [..._results] : <AppAlbum>[];
    _focus.unfocus();
    setState(() {
      keyword = word;
      _searchMode = true;
      _searching = true;
      _results = previous;
      _searchError = null;
      if (!retry) {
        _searchSession++;
        _openedOrder = const {};
        _failedSources = [];
      }
    });
    if (!retry) await store.addSearchHistory(word);
    if (!mounted || op != request) return;
    if (targets.isEmpty) {
      setState(() {
        _searching = false;
        _failedSources = [];
        if (!retry) _searchError = '暂无可用音源';
      });
      return;
    }
    void update(AggregateOutcome partial) {
      if (!mounted || op != request) return;
      setState(() {
        _results = [...previous, ...partial.albums];
        _failedSources = partial.failedSources;
      });
    }

    final outcome = await router.aggregateSearch(
      word,
      targets,
      onPartial: update,
    );
    update(outcome);
    if (!mounted || op != request) return;
    setState(() {
      _searching = false;
      if (!retry &&
          outcome.albums.isEmpty &&
          outcome.failedSources.length == targets.length) {
        _searchError = '所有已启用的音源均不可用';
      }
    });
  }

  void _exitSearch() {
    request++;
    _controller.clear();
    _focus.unfocus();
    setState(() {
      _searchMode = false;
      _searchError = null;
      _searching = false;
      _openedOrder = const {};
      _results = const [];
      _failedSources = [];
    });
  }

  void _openAlbum(AppAlbum album) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => AlbumScreen(album: album)));
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final showHistory =
        _focus.hasFocus && _controller.text.trim().isEmpty && !_searchMode;

    return TabScaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Padding(
                    padding: EdgeInsets.only(left: 10),
                    child: Icon(Icons.search, size: 20),
                  ),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('discover_search_field'),
                      controller: _controller,
                      focusNode: _focus,
                      textInputAction: TextInputAction.search,
                      decoration: const InputDecoration(
                        hintText: '搜索书名 / 作者 / 主播',
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(horizontal: 10),
                      ),
                      onChanged: (v) {
                        setState(() {
                          if (v.trim() != keyword) {
                            request++;
                            _searchMode = false;
                            _searching = false;
                          }
                        });
                      },
                      onSubmitted: (_) => _search(),
                    ),
                  ),
                  if (_controller.text.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.cancel),
                      onPressed: _exitSearch,
                    ),
                ],
              ),
            ),
          ),
          if (showHistory) ...[
            _historySection(store),
            _discoveryKeywordsSection(),
          ],
          if (_searchMode)
            Expanded(child: _searchResults())
          else if (_category.isEmpty)
            Expanded(child: _categoryGrid())
          else
            Expanded(child: _categoryView()),
        ],
      ),
    );
  }

  /// 分类宫格首页：按官方 5 组 28 个分类平铺。
  Widget _categoryGrid() {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 24),
      children: [
        for (final group in XimalayaCatalog.groups) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
            child: Text(
              group.name,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          GridView.count(
            crossAxisCount: 4,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 0.92,
            children: [
              for (final cat in group.categories)
                InkWell(
                  key: ValueKey('ximalaya_category_${cat.id}'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _openCategory(cat.id),
                  child: Container(
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: .6),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 8,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(cat.icon, style: const TextStyle(fontSize: 26)),
                        const SizedBox(height: 6),
                        Text(
                          cat.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  /// 分类详情：返回按钮 + 分类名 + 二级分类筛选 chips + 专辑宫格。
  Widget _categoryView() {
    final parts = _category.split('|');
    final id = int.tryParse(parts.first) ?? 0;
    final cat = XimalayaCatalog.find(id);
    final currentSub = parts.length > 1 ? parts[1] : '';
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 12, 0),
          child: Row(
            children: [
              IconButton(
                key: const ValueKey('ximalaya_category_back'),
                icon: const Icon(Icons.arrow_back_ios_new, size: 18),
                tooltip: '全部分类',
                onPressed: _backToGrid,
              ),
              Expanded(
                child: Text(
                  cat?.name ?? '分类',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (cat != null && cat.subs.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: const Text('全部'),
                    selected: currentSub.isEmpty,
                    onSelected: (_) => _openCategory(id),
                  ),
                ),
                for (final s in cat.subs)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(s.name),
                      selected: currentSub == s.value,
                      onSelected: (_) => _openCategory(id, sub: s.value),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(child: _libraryList()),
      ],
    );
  }

  Widget _historySection(LocalStore store) {
    final history = store.searchHistory;
    if (history.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('最近搜索', style: Theme.of(context).textTheme.labelLarge),
              const Spacer(),
              TextButton(
                onPressed: store.clearSearchHistory,
                child: const Text('清空'),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: history.map((kw) {
              return InputChip(
                label: Text(kw),
                onPressed: () {
                  _controller.text = kw;
                  _search();
                },
                onDeleted: () => store.removeSearchHistory(kw),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  /// v2.0.10：搜索发现——空态热搜词（与 iOS 同清单）
  Widget _discoveryKeywordsSection() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('大家都在听', style: Theme.of(context).textTheme.labelLarge),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: RecommendationService.defaultDiscoveryKeywords.map((kw) {
              return InputChip(
                label: Text(kw),
                onPressed: () {
                  _controller.text = kw;
                  _search();
                },
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _searchResults() {
    final groups = editions(_results);
    int score(AppAlbum book) {
      if (book.title == keyword) return 4;
      if (book.title.contains(keyword)) return 3;
      if (book.author == keyword) return 2;
      if (book.teller == keyword) return 1;
      return 0;
    }

    int compare(AppAlbum a, AppAlbum b) => score(b).compareTo(score(a));
    for (final group in groups) {
      group.sort(compare);
    }
    // 从详情返回时保留已经看到的顺序，晚到的音源只在原条目后面补书。
    groups.sort((x, y) {
      final left = _openedOrder[editionKey(x.first)] ?? _openedOrder.length;
      final right = _openedOrder[editionKey(y.first)] ?? _openedOrder.length;
      return left != right ? left.compareTo(right) : compare(x.first, y.first);
    });
    final failure = _searchError;
    if (groups.isEmpty && failure != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('暂时无法搜索', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              Text(failure, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.tonal(onPressed: () => _search(), child: const Text('重新搜索')),
            ],
          ),
        ),
      );
    }
    if (groups.isEmpty && _searching) {
      return const Center(child: CircularProgressIndicator());
    }
    final footer = _searching
        ? const LinearProgressIndicator()
        : _failedSources.isEmpty
        ? null
        : Row(
            children: [
              Expanded(child: Text('${_failedSources.join("、")}暂不可用',
                style: Theme.of(context).textTheme.bodySmall)),
              TextButton(
                onPressed: () => _search(retry: true),
                child: const Text('重试失败音源'),
              ),
            ],
          );
    if (groups.isEmpty) {
      return Column(
        children: [
          const Expanded(child: Center(child: Text('暂无匹配结果'))),
          if (footer != null)
            Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: footer),
        ],
      );
    }
    return _ResultList(
      key: ValueKey(_searchSession),
      groups: groups,
      footer: footer,
      onOpen: () {
        _openedOrder = {
          for (var n = 0; n < groups.length; n++) editionKey(groups[n].first): n,
        };
      },
    );
  }

  Widget _libraryList() {
    if (_loading && _albums.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _albums.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            TextButton(onPressed: () => _load(), child: const Text('重试')),
          ],
        ),
      );
    }
    if (_albums.isEmpty) {
      return const EmptyView(icon: Icons.auto_stories, title: '暂无内容');
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollEndNotification &&
            notification.metrics.extentAfter < 200 &&
            _hasMore &&
            !_loading) {
          _load(refresh: false);
        }
        return false;
      },
      // v2.4.2：下拉刷新——用户可主动更新榜单。
      child: RefreshIndicator(
        onRefresh: () => _load(refresh: true),
        child: BookGrid(
          itemCount: _albums.length,
          itemBuilder: (_, n) {
            final album = _albums[n];
            return BookTile(
              key: ValueKey('discover_album_row_$n'),
              album: album,
              onTap: () => _openAlbum(album),
            );
          },
        ),
      ),
    );
  }
}

/// 搜索和版本选择各自持有滚动位置，只有提交新搜索才重建列表。
class _ResultList extends StatefulWidget {
  const _ResultList({super.key, required this.groups, this.footer, this.onOpen});

  final List<List<AppAlbum>> groups;
  final Widget? footer;
  final VoidCallback? onOpen;

  @override
  State<_ResultList> createState() => _ResultListState();
}

class _ResultListState extends State<_ResultList> {
  final _scroll = ScrollController(keepScrollOffset: false);
  Object? _lastOpened;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _open(List<AppAlbum> group, Object id) {
    widget.onOpen?.call();
    setState(() => _lastOpened = id);
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => group.length == 1
          ? AlbumScreen(album: group.first)
          : Scaffold(
              appBar: AppBar(title: const Text('选择版本')),
              body: _ResultList(groups: [for (final book in group) [book]]),
            ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.groups.length;
    return ListView.separated(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      itemCount: count + (widget.footer == null ? 0 : 1),
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 82),
      itemBuilder: (_, index) {
        if (index == count) return widget.footer!;
        final group = widget.groups[index];
        final book = group.first;
        final isSearch = widget.onOpen != null;
        final id = isSearch ? editionKey(book) : book.key;
        return Material(
          key: ValueKey(isSearch ? 'discover_search_row_$index' : book.key),
          color: id == _lastOpened
              ? Theme.of(context).colorScheme.primary.withValues(alpha: .09)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: _SearchResultRow(
            book: book,
            versions: group.length,
            onTap: () => _open(group, id),
          ),
        );
      },
    );
  }
}

class _SearchResultRow extends StatelessWidget {
  const _SearchResultRow({
    required this.book,
    required this.onTap,
    this.versions = 1,
  });

  final AppAlbum book;
  final VoidCallback onTap;
  final int versions;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final colors = Theme.of(context).colorScheme;
    final grouped = versions > 1;
    final narrator = (book.teller?.trim().isNotEmpty ?? false)
        ? book.teller!.trim()
        : book.author?.trim() ?? '';
    final details = [
      SourceRegistry.displayName(book.source),
      if (book.chapterCount != null) '${book.chapterCount} 集',
      if (book.status == 0) '已完结',
      if (book.source == SourceRegistry.ytysxs && (book.playCount ?? 0) > 0)
        '${book.playCount} 次浏览',
    ];
    final badges = [
      if (grouped) '$versions 个版本' else ...[
        if (store.isFavorite(book.key)) '已收藏',
        if (store.historyFor(book.key) != null) '听过',
      ],
    ];

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          children: [
            CoverImage(url: book.coverUrl, size: 70),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(book.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  if (narrator.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(narrator, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant)),
                  ],
                  const SizedBox(height: 4),
                  Text(details.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant)),
                ],
              ),
            ),
            if (badges.isNotEmpty) ...[
              const SizedBox(width: 6),
              Column(
                spacing: 4,
                children: [
                  for (final label in badges)
                    Container(
                      constraints: const BoxConstraints(maxWidth: 88),
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(7),
                        color: grouped ? colors.primaryContainer : colors.surfaceContainerHighest,
                      ),
                      child: Text(label, textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600,
                          color: grouped ? colors.onPrimaryContainer : colors.onSurfaceVariant)),
                    ),
                ],
              ),
            ],
            const SizedBox(width: 6),
            Icon(Icons.chevron_right, color: colors.outline, size: 18),
          ],
        ),
      ),
    );
  }
}
