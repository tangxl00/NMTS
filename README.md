<p align="center"><img src="docs/nmts-mark.svg" width="128" alt="牛马听书：书页与耳机"></p>

# 牛马听书 · NMTS

忙完了，听一会儿。

NMTS 是一个独立的 Android / iOS 听书应用，保留书架、章节续听与后台播放，让每次打开都能接着上次的故事。项目从 [tingshu](https://github.com/tangxl00/tingshu) 演变而来，使用自己的应用身份、更新入口和发布流程。

1.0.3 起，iOS 书架固定使用 NMTS 私有数据库，首次升级只读复制旧库，缓存及 WebDAV 备份分别隔离。与朝夕听书同时安装及重签时的备份保护、迁移行为和验证边界见 [数据隔离说明](docs/storage-isolation.md)。

[GitHub Releases](https://github.com/tangxl00/NMTS/releases) · [构建记录](https://github.com/tangxl00/NMTS/actions) · [云端接入说明](docs/nmts-cloud.md)

当前源码版本为 **1.0.4（5）**。版本号表示源码目标；安装包是否可用、构建是否通过，以对应提交的 Actions 和正式 Release 为准。仓库中的历史 `v2.*` 文档记录了继承代码的历史，不是 NMTS 的发布承诺。

仓库使用现有环境中的专属 `nmts-api` 云函数与 `/nmts` 路径，保留原版函数、路由和配置。普通喜马拉雅接口在云端适配；部署版本、分类可用性及客户端构建结果以对应提交的 Actions 为准。目录元数据检查不代表实际音频播放已经验证。

## 日常收听

- **账户注册与登录**：1.0.4 起从「我的 → 账户」进入，支持用户名密码、邀请码注册、记住登录、改密和设备移除；首次管理员初始化见 [账户说明](docs/nmts-accounts.md)。
- **书架与续听**：收藏常听的作品，保留章节和播放位置。
- **发现与搜索**：顶部横向切换有声书、相声评书、儿童、历史、广播剧，下拉选择三级分类，书籍按封面宫格排列；请求失败时保留重试入口。
- **播放器**：章节切换、倍速、睡眠定时、后台与锁屏控制。
- **独立外观**：当前暂用「奶油贴纸」牛马双角色、薄荷绿耳机与书页标识，双端使用新的开屏设计。

音源可用性取决于已配置的服务和内容授权。云端音源未配置时会提示配置状态；不会把登录失败、超时或上游错误显示为空分类。

## 两个应用可以并存

| 项目 | NMTS 配置 |
|---|---|
| 显示名称 | 牛马听书 |
| Android 正式包名 | `com.tangxl00.nmts` |
| Android CI 预览包名 | `com.tangxl00.nmts.preview` |
| iOS Bundle ID | `com.tangxl00.nmts.ios` |
| 深链协议 | `nmts://` |
| 更新与正式安装包 | `tangxl00/NMTS` 的 Releases |
| Android 正式附件 | `nmts-android-release.apk` |
| iOS 正式附件 | `NMTS-unsigned-<版本>-<build>.ipa` |

NMTS 的应用标识与原版不同，安装后独立保存数据。不要将原版的安装包或签名配置作为 NMTS 更新。CI 预览版与正式版也使用不同的 Android 包名。iOS IPA 未签名，需要使用自己的签名方式安装。

## 音源和 Cookie 放在哪里

新增的云端音源接入按以下链路工作：

```text
NMTS 客户端 → NMTS 鉴权接口 → 已获授权的内容服务
                              ↑
                      云端运行时注入凭据
```

客户端只编入公开的 `NMTS_CLOUD_BASE_URL`。云端显式开启公开模式且未配置 Cookie 时，正常公开内容无需个人授权码；配置 Cookie 后自动要求独立、可撤销的用户授权。音源请求与可选 Cookie 注入均在云端完成，Cookie 不进入客户端、GitHub 构建参数或 Release 附件。旧的 `/xmly-session` 凭据下发接口永久返回 `410 Gone`。公开的 `/v1/sources` 仅提供 NMTS 单音源目录元数据。

不要把 Cookie 粘贴到 Issue、PR、工作流输入、仓库变量、源码或构建日志中。曾经公开过的凭据应在原服务撤销并更换；新增忽略规则无法清除 Git 历史中的旧凭据。

仓库还保留原项目的其他公开源适配代码及兼容配置。它们与新云端音源接入分别维护，不能据此推断所有遗留接口都已完成迁移。云端服务、分类检测的配置和限制见 [接入说明](docs/nmts-cloud.md)。

## 构建、检测与发布

所有依赖安装、图标生成、构建、打包、测试、lint、语法检查、静态分析、安全检查与运行验证，只能在 **GitHub Actions 的 GitHub 托管 runner** 上执行。产物和报告保留在 GitHub，不下载到本地作检查或交付。

| 工作流 | 作用 |
|---|---|
| [NMTS source guards](https://github.com/tangxl00/NMTS/actions/workflows/independence.yml) | 检查应用身份、版本一致性、工作流与当前源码凭据模式 |
| [NMTS cloud contracts](https://github.com/tangxl00/NMTS/actions/workflows/nmts-cloud.yml) | 用固定数据验证云端接口契约及凭据边界 |
| [NMTS category metadata](https://github.com/tangxl00/NMTS/actions/workflows/nmts-categories.yml) | 手动检查已授权云端服务的分类元数据；未配置时明确跳过 |
| [NMTS Android](https://github.com/tangxl00/NMTS/actions/workflows/android.yml) | Flutter 与原生测试、分析、ARM64 APK 构建及身份校验 |
| [NMTS iOS](https://github.com/tangxl00/NMTS/actions/workflows/ios.yml) | 模拟器单元测试、设备归档及未签名 IPA |
| [Prepare NMTS release draft](https://github.com/tangxl00/NMTS/actions/workflows/publish.yml) | 为同一提交运行验证，使用 NMTS 独立签名，准备双端 Release 草稿 |
| [NMTS IPA metadata](https://github.com/tangxl00/NMTS/actions/workflows/ipa-metadata.yml) | 根据正式 Release 的元数据记录 IPA 校验信息 |

普通 Android CI 产物是 `nmts-android-preview.apk`，用于单独安装的预览应用。只有发布工作流使用 NMTS 专属签名生成正式包；缺少签名时发布预检会明确失败。

图标在 GitHub runner 上由 `tools/render_nmts_brand.py` 从 `docs/branding/nmts-cream.svg` 生成，覆盖双端主图标、备选图标及图标选择缩略图。此版为用户暂定设计，保留继续调整的空间。云端契约通过后才生成 `service.zip` 与 `SHA256SUMS.txt`，保存为同一提交的 Actions artifact；该工作流只准备部署包。

维护者先在仓库 **Variables** 配置公开 HTTPS 基址 `NMTS_CLOUD_BASE_URL`，再在 **Secrets** 配置下列四项独立 Android 签名凭据：

- `NMTS_ANDROID_KEYSTORE_BASE64`
- `NMTS_ANDROID_STORE_PASSWORD`
- `NMTS_ANDROID_KEY_ALIAS`
- `NMTS_ANDROID_KEY_PASSWORD`

在 `main` 上手动运行发布草稿工作流，版本和 build 必须与双端源码一致。全部验证通过后，安装包、SHA-256 和提交出处保留在 GitHub Release 草稿中，审核后在 GitHub 发布。通过工作流令牌创建的发布事件可能不会触发后续工作流，正式发布后应核对或手动运行 IPA metadata 工作流。

## 代码目录

```text
android_app/          Flutter 客户端及 Android 原生能力
ios/tingshu/          SwiftUI 客户端与测试；保留内部工程目录名
tingyou-update-proxy/ NMTS 服务接口及兼容更新服务
.github/workflows/   GitHub 托管构建、验证和发布流程
tools/               只在 GitHub runner 处理的生成与发布工具
docs/                云端契约、新标识及历史版本说明
```

## 内容与开源

仅接入用户自有或取得使用授权的内容。Cookie 存在云端并不代表获得内容权益；平台账号的订阅或购买权限仍由内容服务校验。本项目与相关内容平台无官方关联。

代码沿用 [MIT 协议](android_app/LICENSE)。感谢原项目及其引用的开源工作。
