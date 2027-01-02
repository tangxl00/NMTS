# NMTS 云端接入

本文描述源码提供的接入边界。完成代码、通过固定数据测试、部署成功及实际内容可用是不同状态；请分别记录实际结果。

现有环境中已创建专属 `nmts-api` 函数与 `/nmts` 网关路径，原有资源保持独立。运行时设置 `NMTS_AUDIO_PROVIDER=ximalaya`，接现有普通喜马拉雅接口；部署 SHA、真实分类结果和客户端构建结果以同一提交的 GitHub Actions 为准。仓库遗留的 `XMLY_SESSION_KEY` 不会被 NMTS 构建和发布工作流读取。元数据检查不请求音频，也不证明实际播放已经通过。

## 部署与配置

按用户确认的隔离方式，在现有 CloudBase 环境中新建 `nmts-api` HTTP 函数，并使用独立 `/nmts` 网关路径；保留原函数、路由与配置。HTTP 入口为 `tingyou-update-proxy/server.js`，运行时使用 `Nodejs24.11`，`scf_bootstrap` 显式启动 `/var/lang/node24/bin/node`，监听 9000。依赖安装、测试、部署包生成及上传均安排在 GitHub 托管 runner；不在开发机器生成或下载部署包。

云端音源接口使用六种操作：`search`、`browse`、`ranks`、`album`、`chapters`、`play`。内置适配器请求现有普通目录接口；播放地址只取普通 `/tracks/<id>.json` 响应中的现成 HTTPS 直链，缺失时返回内容不可用，不进行付费接口回退或解密。另可选择提供已取得使用授权、与下方契约一致的 HTTPS 内容服务。

普通播放响应中的 `play_path_64`、`play_path_32`、`play_path` 按顺序独立规范化并检查；去除首尾空白、将 `http://` 和 `//` 规范为 HTTPS。空值、非字符串或不符合媒体域名与地址校验的候选不会遮住后续有效候选；没有可用候选时返回 `PLAYBACK_URL_UNAVAILABLE`，只请求一次普通接口，不探测媒体。

在云平台的密钥管理或受保护的服务环境配置中设置：

| 云端运行时变量 | 用途 |
|---|---|
| `NMTS_AUDIO_PROVIDER` | `ximalaya` 启用内置普通接口；未设置时使用下方自有内容服务协议 |
| `NMTS_AUDIO_PUBLIC` | `1` 显式开放无 Cookie 的内置公开接口；配置 Cookie 后匿名访问自动关闭 |
| `NMTS_AUDIO_UPSTREAM` | 内容服务的 HTTPS 基址；不含查询参数或嵌入凭据 |
| `NMTS_AUDIO_TOKEN` | 仅发给内容服务的服务令牌 |
| `NMTS_AUDIO_COOKIE` | 内容服务确实需要时才配置的 Cookie；可留空 |
| `NMTS_AUDIO_MEDIA_HOSTS` | 内容服务允许返回的音频 HTTPS 主机，英文逗号分隔 |
| `NMTS_AUDIO_CLIENT_TOKEN_SHA256S` | 可撤销客户端访问码的 SHA-256 摘要，英文逗号分隔 |
| `NMTS_AUTH_ENV_ID` | 使用 CloudBase 用户令牌验证时的独立环境 ID |
| `NMTS_AUDIO_METADATA_TOKEN_SHA256` | 专用目录检查访问码的摘要；只允许 `browse`，不能解析播放地址 |
| `NMTS_PATH_PREFIX` | 专属网关路径前缀 `/nmts` |
| `NMTS_DEPLOY_SHA` | 实际部署的源码提交；`GET /nmts/health` 只返回此版本标识 |

内置公开模式不需要 `NMTS_AUDIO_UPSTREAM`、服务令牌或 Cookie；媒体仅允许 `xmcdn.com` 与其子域。配置 Cookie 或使用自有内容服务时，配置独立、高熵、可撤销的用户访问码摘要，定向交付访问码；不要提交访问码或在安装包中硬编码。未配置摘要列表时使用 CloudBase 用户令牌验证；验证配置缺失时拒绝访问。即使公开模式开启，主动提交的无效访问码也不会被忽略。

GitHub 仓库 Variables 只需要公开的 `NMTS_CLOUD_BASE_URL`，例如服务的 HTTPS 基址。双端构建读取它；源码为空时会提示未配置。**内容服务 Cookie 与服务令牌不需要提供给 GitHub Actions**。

部署时保留云端既有受保护配置，上传范围仅限所需源码与依赖。避免将环境导出、`.env`、凭据文件及 Cookie 文件加入部署包、Actions artifact 或 Release。错误日志只记录状态与请求标识，避免输出上游请求头和完整响应。

## 客户端契约

客户端发起 `GET /audio/v1/<操作>`。公开模式可不带用户凭据；受保护模式在 `Authorization: Bearer <用户访问码或用户令牌>` 中携带凭据，只用于 NMTS 验证，不作为上游平台 Cookie。

允许的查询字段为 `q`、`page`、`category`、`subcategory`、`albumId`、`chapterId`。`browse` 的 `category` 使用数字分类 ID，细分分类通过可选的 `subcategory` 传递；不要把分类名称替代数字 ID。不接受任意 URL 或任意请求头透传。云端按操作构造上游请求并注入服务令牌与可选 Cookie，只返回投影后的业务字段。

| 操作 | JSON 结果 |
|---|---|
| `search`、`browse` | `items` 专辑数组、`hasMore` |
| `ranks` | `boards`，每项含 `title`、`subtitle`、`albums` |
| `album` | `album` 专辑对象，找不到时为 `null` |
| `chapters` | `items` 章节数组 |
| `play` | `url`，必须为白名单 HTTPS 媒体地址 |

专辑字段包括 `albumId`、`title`、`author`、`teller`、`coverUrl`、`intro`、`category`、`categoryId`、`type`、`typeId`、`status`、`chapterCount`、`updatedAt`、`playCount`、`available`；`source` 由 NMTS 服务固定提供。章节字段包括 `chapterId`、`index`、`title`、`durationSec`、`isPaid`。上游不得在这些字段中回显任何服务凭据。

内置目录的封面沿用原客户端的地址规范化：支持绝对地址、`//` 协议相对地址以及补到 `https://imagev2.xmcdn.com/` 的存储相对路径；移除 `!` 图片处理后缀，返回原图的 HTTPS 地址。仅接受 `xmcdn.com` 及其子域，多个已知封面字段按首个有效值选择，空值或无效值不会挡住后续有效封面。规范化不请求或代理图片，也不将平台 Cookie 或个人授权头发往图片地址。

未授权、未配置、超时和上游故障保留独立错误状态。只有成功返回的空数组才能标记为空分类；不能依据一次错误请求删除分类。固定数据契约测试通过，也不能证明某个真实分类已经可用。

公开的 `GET /v1/sources` 只下发 NMTS 单音源的目录元数据与能力说明，不包含私有上游地址或服务凭据。旧 `/xmly-session` 永久返回 `410 Gone`，不再下发 Cookie。应用访问令牌、平台 Cookie 和媒体短时地址应分别管理。

## 个人接入授权与内容平台权限

`GET /audio/v1/access` 只核对 NMTS 接入权限，个人凭据成功返回 `{"access":"personal"}`，不请求上游服务、播放地址或媒体。目录检查专用凭据只能 `browse`，不能通过此验证；即使误把同一摘要加入个人列表，也仍保持目录权限。新版客户端先核对该能力，再验证目录结构。旧服务未提供此接口时明确提示更新云端，不降级把目录凭据当成个人码。

个人授权码只允许访问 NMTS 服务，不能代替内容平台账号的登录状态、订阅或购买权益。云端 Cookie 配置项存在，不代表平台会话仍有效或某章节可访问。

错误仅返回固定、脱敏的 `code`，客户端使用本地文案，不展示上游原始错误正文：

| code | 含义 |
|---|---|
| `ACCESS_REQUIRED` | 未提供有效 NMTS 接入凭据（401） |
| `ACCESS_SCOPE_DENIED` | NMTS 接入权限不允许当前操作，例如目录专用码（403） |
| `UPSTREAM_ACCESS_DENIED` | 内容平台拒绝云端请求，可能涉及登录状态或内容权限（403） |
| `PLAYBACK_URL_UNAVAILABLE` | 普通响应未提供可用播放地址，不能据此断言未购买（502） |
| `UPSTREAM_UNAVAILABLE` | 上游服务或响应暂不可用 |

普通播放响应没有可用地址时，函数日志记录固定事件 `nmts_playback_url_unavailable`。日志仅包含是否配置云端会话，以及三个已知候选字段的 `missing`、`null`、`non_string`、`empty`、`rejected` 状态；不记录凭据、响应正文、媒体 URL、书名或章节 ID。`cookieConfigured=true` 仅代表配置存在，不证明平台登录状态有效。诊断不增加任何接口回退或媒体请求。

在 GitHub 手动运行 `NMTS cloud contracts` 时，可填写 `diagnose_book` 抽查匹配书目，或开启 `diagnose_categories` 对比有声书（3）、相声评书（12）、儿童（6）、历史（9）、广播剧（15）的目录首页。每类最多两张专辑，每张最多前两章；单项请求失败后继续其他样本，最终按失败数报告执行结果。脚本区分字段缺失与 `null`，只输出公开 ID、固定候选状态及白名单数值和布尔标记，不输出书名、原始正文或媒体地址。该抽样不带 Cookie，只检查普通 JSON，不请求媒体；地址存在不代表真实播放通过，地址为空也不能判定整个分类不可用或账号没有权益。

本次诊断不增加付费接口回退或解密，也不改变内容权限。线上日志中目录成功、播放返回 403 只能定位到播放阶段；旧响应没有细分原因，不能单靠旧文案判定是否缺少会员权益。

## 验证与交付

`NMTS deployed transport` 只在部署完成后手动触发，或作为正式发布的前置检查执行，不随检查脚本的 push 自动探测旧服务。它要求线上服务支持个人授权能力校验；云端仍为旧版时会明确失败，正式发布不能绕过此检查。源码契约测试仍在每次相关 push / PR 的 GitHub runner 上运行。

1. 在 GitHub Actions 运行 `NMTS source guards` 与 `NMTS cloud contracts`，记录提交 SHA、运行链接和实际结果。
2. 在同一提交运行 Android 与 iOS 工作流，核对应用身份、版本号和测试结果。
3. 对已授权服务手动运行 `NMTS category metadata` 工作流：使用公开 Variable `NMTS_CLOUD_BASE_URL` 和仅用于这次目录访问的 Secret `NMTS_AUDIO_CHECK_TOKEN`。缺少任一项时报告 `skipped`，不请求内容。检查只读目录和分类元数据，逐类记录有内容、成功为空或请求错误；不请求 `play`，不获取音频。Cookie 不得出现在命令、输出或报告中。
4. 配置齐全后再执行云端部署与相应验证。没有云端凭据或服务未配置时明确报告阻塞，不把固定数据测试当作实际部署验证。
5. 安装包、部署包、测试报告与诊断文件留在 GitHub，交付时提供 Actions / Release 链接。

`source_config.json` 和 `tools/gen_source_config.py` 为原有公开源保留兼容用途，不用于保存 NMTS 云端音源的 Cookie、服务令牌或私有上游配置。

`NMTS cloud contracts` 在 GitHub 托管 runner 上执行 `node --test test/*.cjs sources.test.js`。只有该任务通过，后续 package 任务才会运行 `bash ci-package.sh`，把 `service.zip` 和 `SHA256SUMS.txt` 保存在同一提交的远端 artifact 中。打包成功不能证明服务已部署或运行时凭据正确。
