import 'package:flutter_test/flutter_test.dart';
import 'package:tingyou/ios_style/ximalaya_catalog.dart';

void main() {
  test('发现入口不包含确认空的分类或空分组，并保留有内容的子分类', () {
    expect(XimalayaCatalog.discoveryCategories.map((category) => category.id), [3, 12, 6, 9, 15]);
    final visible = XimalayaCatalog.groups.expand((group) => group.categories).toList();
    expect(visible.map((category) => category.id).toSet(),
        {3, 2, 12, 4, 6, 9, 8, 13, 5, 15});
    expect(XimalayaCatalog.groups.every((group) => group.categories.isNotEmpty), isTrue);
    expect(visible.every((category) => category.subs.length == 8), isTrue);
    expect(XimalayaCatalog.allGroups.expand((group) => group.categories).length, 28);
    expect(XimalayaCatalog.find(48)?.name, '段子');
  });
}
