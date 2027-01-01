import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'album_screen.dart';
import 'source_router.dart';
import 'widgets.dart';
import 'ximalaya_catalog.dart';

/// 热榜 Tab：喜马拉雅官方热榜（/revision/rank/v3/element）。
/// 一次拉取返回 6 个子榜（精选/人气/热播/飙升/畅销/上新），榜单内按宫格展示。
class HotScreen extends StatefulWidget {
  const HotScreen({super.key});

  @override
  State<HotScreen> createState() => _HotScreenState();
}

class _HotScreenState extends State<HotScreen> {
  int _selected = 0;
  List<XimalayaRankBoard> _boards = const [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted || _loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final boards = await context.read<SourceRouter>().ximalayaRankBoards();
      if (!mounted) return;
      setState(() {
        _boards = boards;
        if (_selected >= boards.length) _selected = 0;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _boards = const [];
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return TabScaffold(
      body: Column(
        children: [
          if (_boards.isNotEmpty)
            SizedBox(
              height: 48,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                itemCount: _boards.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, i) => ChoiceChip(
                  label: Text(_boards[i].title),
                  selected: i == _selected,
                  onSelected: (_) => setState(() => _selected = i),
                ),
              ),
            ),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _boards.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _boards.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            TextButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }
    if (_boards.isEmpty) {
      return const Center(child: Text('暂无榜单'));
    }
    final board = _boards[_selected];
    final albums = board.albums;
    return RefreshIndicator(
      onRefresh: _load,
      child: Column(
        children: [
          if (board.subtitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  board.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
          Expanded(
            child: BookGrid(
              itemCount: albums.length,
              itemBuilder: (context, i) => BookTile(
                album: albums[i],
                rank: i + 1,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => AlbumScreen(album: albums[i]),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
