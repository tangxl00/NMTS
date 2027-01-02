# NMTS 发现页实际组件预览

Source commit: 84387147225283af4e8271ef22eda030bb443a3d

由实际 Flutter DiscoverScreen 在 GitHub 托管 runner 渲染；非真机截图。
分类菜单参考朝夕听书发现页：单行彩色胶囊，点击直接下拉，当前选项带勾；选择文学等子分类后胶囊显示子分类名，切换其他父分类后原胶囊恢复父类名。五分类在窄屏可横滑，书籍三列宫格。
参考实现：tangxl00/tingshu 的 225a74b0d39c19db4c6a5cb85e8287ef68939aca；沿用 NMTS 自己的分类与目录数据。
使用实际页面组件与 CI 模拟目录元数据，非真实推荐书籍，不包含音频或个人书架数据。全部图像仅保留在 GitHub。

| 浅色首屏 | 浅色下拉菜单 |
| --- | --- |
| ![](discover-light-top.png) | ![](discover-light-bottom.png) |

| 深色首屏 | 深色下拉菜单 |
| --- | --- |
| ![](discover-dark-top.png) | ![](discover-dark-bottom.png) |

| 浅色选中文学 | 深色选中文学 |
| --- | --- |
| ![](discover-light-selected.png) | ![](discover-dark-selected.png) |
