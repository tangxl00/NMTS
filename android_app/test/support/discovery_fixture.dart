import 'package:tingyou/ios_style/models.dart';
import 'package:tingyou/ios_style/source_router.dart';
import 'package:tingyou/ios_style/ximalaya_catalog.dart';

/// CI 元数据示例：不请求外部服务，不写入收藏，不包含媒体。
class DiscoveryFixtureRouter extends SourceRouter {
  final calls = <String>[];
  @override
  Future<({List<AppAlbum> items, bool hasMore})> discoverCategory(
    String source, String categoryId, {int page = 1}
  ) async {
    calls.add(categoryId);
    final parts = categoryId.split('|');
    final category = XimalayaCatalog.find(int.parse(parts.first))!;
    final label = parts.length > 1 ? parts[1] : category.name;
    return (items: [
      for (var index = 1; index <= 9; index++)
        AppAlbum(albumId: category.id * 100 + index, title: '$label · $index',
          teller: 'CI 目录示例', chapterCount: 20, status: 0, source: source),
    ], hasMore: false);
  }
}
