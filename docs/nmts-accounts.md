# NMTS 账户注册与登录

本模块迁移自 SXYD 提交 `31f953611a29c5a6b2797e6cf7a3a645801487d2` 的用户名密码账户机制。NMTS 接入基准为 `acaa0f511b881a32690dc37781e12e5b8b358007`。

## 使用方式

Android 和 iOS 均从「我的 → 账户」进入。注册需要用户名、密码和重复密码；默认为邀请注册，由管理员生成邀请码。管理员可以切换邀请、开放或关闭注册。登录可选择记住登录状态，普通会话最长一天，记住登录最长三十天，每个账户最多保留两个有效登录会话。账户页面支持退出、修改密码和移除其他设备；会话是否有效以服务器响应为准。

这是独立的账户入口，不强制拦截 NMTS 原有收听功能。账户登录不授予第三方内容访问权限，也不替换已有的个人云端音源授权码。书架、缓存和收听进度继续按原有设备存储方式保存，未增加账户分区或跨设备同步。

## 修改范围

仅两个原有文件增加账户入口：

- `android_app/lib/ios_style/mine_screen.dart`：导入新增账户组件并插入一行入口。
- `ios/tingshu/tingshu/UI/Mine/MineScreen.swift`：在现有列表插入账户入口组件。

账户界面、网络请求、会话存储、云函数、测试和工作流均为新增文件。原有入口、书架、播放器、音源、数据库和工程配置没有为本模块改写。

## 独立后端

沿用客户端已有公开 `NMTS_CLOUD_BASE_URL`，账户路径为 `accounts/<action>`。当前 NMTS 前缀为 `/nmts`，因此网关为 `/nmts/accounts`，独立事件函数为 `nmts-auth`，独立集合为 `nmts_accounts`。新函数使用现有 NoSQL 环境的运行时 SDK，不将云端密钥编入客户端。

`GET session` 返回账户状态；其余操作使用 `POST application/json`。请求头为 `X-NMTS: 1`，已登录请求另带 `X-NMTS-Account`。账户 Cookie 名为 `__Secure-nmts_sid`，路径 `/nmts/accounts/`，带 `Secure; HttpOnly; SameSite=Strict`。原生端使用独立会话存储，不接收其他应用的账户 Cookie，不保存密码，不跟随账户请求重定向。

数据库集合必须使用 `ADMINONLY`。服务端通过事务处理用户名唯一、邀请码扣减、会话撤销和管理员权限。对公开请求返回的数据不包含密码摘要、会话摘要、完整请求头或云平台上下文。

## 首次初始化

首次部署配置随机一次性初始化密钥的 SHA-256 摘要 `NMTS_ACCOUNT_SETUP_HASH`，只接受 64 位十六进制摘要。`ensureSettings` 只在集合中没有 settings 时写入邀请模式与摘要，已有设置不会被覆盖。首次由持有初始化密钥的管理员在账户页选择用户名和密码。成功后数据库 settings 保存 owner 并移除初始化摘要，旧初始化密钥不能再次创建管理员。不存在默认用户名和密码。

初始化密钥只交给维护者，不放进源码、Actions 输入、Issue 或日志。不要对 `reader_accounts` 或已有线上身份数据运行初始化；新服务不共享 SXYD 的账户。服务未配置时会明确提示并允许重试。

## GitHub 验证与部署

所有依赖安装、契约测试、Flutter 测试与分析、Xcode 测试、构建、打包和运行验证均只在 GitHub Actions 的 GitHub 托管 runner 上执行。不得在本地运行或下载产物。

- `NMTS account contracts` 验证账户服务契约、Cookie、角色、邀请码、会话和本次变更范围，并在 GitHub 打包函数。
- 原有 `NMTS Android` 与 `NMTS iOS` 工作流验证新增客户端代码并保存 APK、IPA 和检测报告。
- 包上传仅从 GitHub runner 使用短期 `NMTS_ACCOUNT_UPLOAD_URL` 和 `NMTS_ACCOUNT_UPLOAD_HEADERS` Secrets 直接 PUT 到 CloudBase。上传凭据过期后重新签发，完成后删除这两个临时 Secrets。不能把部署包下载到开发机器再上传。
- 临时 COS 上传主机无法从 GitHub runner 访问时，使用 `NMTS compact account deployment`：在 GitHub runner 使用固定版本 esbuild 打包 SDK，ZIP 小于 1.5 MB 后通过 Manager SDK `deployMode=zip` / `Code.ZipFile` 管理 API 直接创建独立函数。运行时依赖仍在 GitHub 构建，不启用云端安装。此工作流仅手动部署，使用短期管理凭证和初始化摘要，完成后删除临时 Secrets。
- 云端 `NMTS_ACCOUNT_DEPLOY_SHA` 必须记录实际部署提交；`GET /nmts/accounts/health` 仅公开固定服务标识和该 SHA。线上验证也由 GitHub runner 完成。

验证结论以相同提交 SHA 的 Actions 运行结果为准。源码、后端部署和安装包是不同状态，未执行或尚未部署时必须明确说明。
