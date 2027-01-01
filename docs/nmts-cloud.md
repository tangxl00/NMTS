# NMTS 云端接入

本文描述源码提供的接入边界。完成代码、通过固定数据测试、部署成功及实际内容可用是不同状态；请分别记录实际结果。

当前接入状态：已为仓库配置专属 `/nmts` 路径的公开 `NMTS_CLOUD_BASE_URL`；NMTS 专属云端服务和运行时音源配置尚未部署验证。仓库遗留的 `XMLY_SESSION_KEY` 不会被 NMTS 客户端构建和发布工作流读取，也不能证明独立服务已配置。真实音源、各分类和音频播放均未验证。

## 部署与配置

按用户确认的隔离方式，在现有 CloudBase 环境中新建 `nmts-api` HTTP 函数，并使用独立 `/nmts` 网关路径；保留原函数、路由与配置。HTTP 入口为 `tingyou-update-proxy/server.js`，运行时使用 `Nodejs24.11`，`scf_bootstrap` 显式启动 `/var/lang/node24/bin/node`，监听 9000。依赖安装、测试、部署包生成及上传均安排在 GitHub 托管 runner；不在开发机器生成或下载部署包。

云端音源接口使用六种操作：`search`、`browse`、`ranks`、`album`、`chapters`、`play`。接入方应提供已取得内容使用授权、与下方契约一致的 HTTPS 服务。项目不提供提权、付费内容解密或凭据共享功能。

在云平台的密钥管理或受保护的服务环境配置中设置：

| 云端运行时变量 | 用途 |
|---|---|
| `NMTS_AUDIO_UPSTREAM` | 内容服务的 HTTPS 基址；不含查询参数或嵌入凭据 |
| `NMTS_AUDIO_TOKEN` | 仅发给内容服务的服务令牌 |
| `NMTS_AUDIO_COOKIE` | 内容服务确实需要时才配置的 Cookie；可留空 |
| `NMTS_AUDIO_MEDIA_HOSTS` | 内容服务允许返回的音频 HTTPS 主机，英文逗号分隔 |
| `NMTS_AUDIO_CLIENT_TOKEN_SHA256S` | 可撤销客户端访问码的 SHA-256 摘要，英文逗号分隔 |
| `NMTS_AUTH_ENV_ID` | 使用 CloudBase 用户令牌验证时的独立环境 ID |
| `NMTS_AUDIO_METADATA_TOKEN_SHA256` | 专用目录检查访问码的摘要；只允许 `browse`，不能解析播放地址 |
| `NMTS_PATH_PREFIX` | 专属网关路径前缀 `/nmts` |
| `NMTS_DEPLOY_SHA` | 实际部署的源码提交；`GET /nmts/health` 只返回此版本标识 |

配置客户端访问码摘要时使用独立、高熵的用户访问码，定向交付给被授权的用户；不要提交访问码或在所有安装包中硬编码同一码。未配置摘要列表时，服务使用独立环境的用户令牌验证；缺少验证配置时应拒绝访问。访问码或 Cookie 轮换在云端进行。

GitHub 仓库 Variables 只需要公开的 `NMTS_CLOUD_BASE_URL`，例如服务的 HTTPS 基址。双端构建读取它；源码为空时会提示未配置。**内容服务 Cookie 与服务令牌不需要提供给 GitHub Actions**。

部署时保留云端既有受保护配置，上传范围仅限所需源码与依赖。避免将环境导出、`.env`、凭据文件及 Cookie 文件加入部署包、Actions artifact 或 Release。错误日志只记录状态与请求标识，避免输出上游请求头和完整响应。

## 客户端契约

客户端发起 `GET /audio/v1/<操作>`，在 `Authorization: Bearer <用户访问码或用户令牌>` 中携带用户凭据。用户凭据只用于 NMTS 访问验证，不作为上游平台 Cookie。

允许的查询字段为 `q`、`page`、`category`、`subcategory`、`albumId`、`chapterId`。`browse` 的 `category` 使用数字分类 ID，细分分类通过可选的 `subcategory` 传递；不要把分类名称替代数字 ID。不接受任意 URL 或任意请求头透传。云端按操作构造上游请求并注入服务令牌与可选 Cookie，只返回投影后的业务字段。

| 操作 | JSON 结果 |
|---|---|
| `search`、`browse` | `items` 专辑数组、`hasMore` |
| `ranks` | `boards`，每项含 `title`、`subtitle`、`albums` |
| `album` | `album` 专辑对象，找不到时为 `null` |
| `chapters` | `items` 章节数组 |
| `play` | `url`，必须为白名单 HTTPS 媒体地址 |

专辑字段包括 `albumId`、`title`、`author`、`teller`、`coverUrl`、`intro`、`category`、`categoryId`、`type`、`typeId`、`status`、`chapterCount`、`updatedAt`、`playCount`、`available`；`source` 由 NMTS 服务固定提供。章节字段包括 `chapterId`、`index`、`title`、`durationSec`、`isPaid`。上游不得在这些字段中回显任何服务凭据。

未授权、未配置、超时和上游故障保留独立错误状态。只有成功返回的空数组才能标记为空分类；不能依据一次错误请求删除分类。固定数据契约测试通过，也不能证明某个真实分类已经可用。

公开的 `GET /v1/sources` 只下发 NMTS 单音源的目录元数据与能力说明，不包含私有上游地址或服务凭据。旧 `/xmly-session` 永久返回 `410 Gone`，不再下发 Cookie。应用访问令牌、平台 Cookie 和媒体短时地址应分别管理。

## 验证与交付

1. 在 GitHub Actions 运行 `NMTS source guards` 与 `NMTS cloud contracts`，记录提交 SHA、运行链接和实际结果。
2. 在同一提交运行 Android 与 iOS 工作流，核对应用身份、版本号和测试结果。
3. 对已授权服务手动运行 `NMTS category metadata` 工作流：使用公开 Variable `NMTS_CLOUD_BASE_URL` 和仅用于这次目录访问的 Secret `NMTS_AUDIO_CHECK_TOKEN`。缺少任一项时报告 `skipped`，不请求内容。检查只读目录和分类元数据，逐类记录有内容、成功为空或请求错误；不请求 `play`，不获取音频。Cookie 不得出现在命令、输出或报告中。
4. 配置齐全后再执行云端部署与相应验证。没有云端凭据或服务未配置时明确报告阻塞，不把固定数据测试当作实际部署验证。
5. 安装包、部署包、测试报告与诊断文件留在 GitHub，交付时提供 Actions / Release 链接。

`source_config.json` 和 `tools/gen_source_config.py` 为原有公开源保留兼容用途，不用于保存 NMTS 云端音源的 Cookie、服务令牌或私有上游配置。

`NMTS cloud contracts` 在 GitHub 托管 runner 上执行 `node --test test/*.cjs sources.test.js`。只有该任务通过，后续 package 任务才会运行 `bash ci-package.sh`，把 `service.zip` 和 `SHA256SUMS.txt` 保存在同一提交的远端 artifact 中。打包成功不能证明服务已部署或运行时凭据正确。
