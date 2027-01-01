# 腾讯云静态下载页维护说明

> 历史归档：以下原版流程不适用于 NMTS，也不再作为可执行维护指引。其本地下载、校验安装包和本地运行测试步骤与当前仓库规则冲突，禁止执行。NMTS 的构建、测试和打包均在 GitHub 托管 runner 上完成，产物保留远端；当前流程见 [NMTS 云端接入](nmts-cloud.md) 与仓库 Actions。

此页与听友客户端更新独立。常规版本只发布到 GitHub，无需上传到腾讯云。以下步骤仅供单独维护旧静态页时参考。

腾讯云静态托管的 `download/` 目录只保留通过校验的最新听书正式版。**每次上传都使用 `tools/publish_tingshu.py`，由工具完成切换和旧版清理。** 在控制台手动上传、推送预览分支或创建 GitHub 标签本身都不会触发这项清理。

## 发布

1. 等 GitHub Actions 完成两个平台的正式构建。把 `tangxl00/tingshu` 最新正式 Release 附带的 `tingyou-android-release.apk` 和 `TingYou-unsigned-X.Y.Z-构建号.ipa` 原样放进同一目录。
2. 在项目根目录使用 Python 3、Node.js、已登录的 GitHub CLI 和已登录的 CloudBase MCP。指定安装包目录、听书环境 ID 及本机 `@cloudbase/cloudbase-mcp` 的 `dist/cli.cjs` 路径。已验证 MCP 2.40.0。请勿提交登录文件或密钥。
3. 运行只读预检，确认环境、版本和清理清单。给同一命令加上 `--apply` 就会执行上传和自动清理。一次只运行一个发布任务。

```sh
python tools/publish_tingshu.py <安装包目录> --env-id <听书环境ID> --mcp <cli.cjs路径>
python tools/publish_tingshu.py <安装包目录> --env-id <听书环境ID> --mcp <cli.cjs路径> --apply
```

始终使用固定链接 `https://<托管域名>/download/` 和对应二维码。旧的版本目录在升级后会失效。CloudBase 默认域名仅供开发测试，手机首次访问可能显示腾讯云确认页。

## 工具如何处理升级

- 比对 GitHub 最新正式版的来源、版本、文件大小和 SHA-256。预览版、缺包、同版本文件不同或云端已有更高版本都会停止发布。
- 在 `download/vX.Y.Z/` 先上传两包、图标与校验清单，回下载核对后再上传版本页。版本页通过校验后才切换 `download/index.html`。核对固定入口和目录返回的内容，再清理旧文件。
- 只处理低版本正式目录中可识别的双端安装包、图标、版本页及校验清单。逐个按完整文件名删除，最后删除校验清单。其他文件、预览目录、网站首页、统计看板和 GitHub Releases 均保留。
- 新包或入口校验失败时不清理旧版。若入口已经切换且可确认仍由本次任务控制，工具会尝试恢复原入口。遇到网络故障或清理中断时，先检查报错，再用同一版本重新执行。已校验的相同文件可以复用。
- 本工具不会触发 GitHub 正式发布，也不会更改应用内更新接口或强制更新规则。

## 本地验证

```sh
python -m unittest discover -s tools -p "test_publish_tingshu.py" -v
```

测试使用模拟托管服务，不会读写实际云端文件。
