<p align="center">
  <img src="assets/logo.png" alt="PI-IOS" width="180">
</p>

# PI-IOS

> **手机是遥控器，服务器是工作台。**

PI-IOS 是一个 iOS 原生客户端（iOS 17+，当前版本 `0.1.9`），用来遥控运行在自己 Linux 服务器上的 **PI-adaptor** Agent Host。要在手机离线期间继续记录 Token 用量并在重连后补齐，请将服务器升级到 PI-adaptor `0.1.7`。

模型请求、工具执行与文件读写都发生在服务器侧；手机只负责「看」「批」「发消息」「配置」。
SSH 凭证、主机指纹、设备令牌、直连证书指纹、模型 API Key 与离线缓存密钥只存本机 Keychain（`ThisDeviceOnly`，不参与 iCloud 同步）。
目标机器是一台空 Linux 服务器：添加 SSH 凭证后，安装、配对、升级都可以直接在手机上完成。

---

## 功能

### 服务器与连接

- 多 Host 管理与侧边栏快速切换，设置页提供高级诊断（`systemd` 服务状态、最近错误、运行版本一致性检查）及当前服务返回的 Pi 版本展示。
- SSH 密码或 OpenSSH 私钥认证（支持 `ssh-ed25519`、`ecdsa-sha2-nistp256/384/521`、`ssh-rsa` 及带口令私钥），支持通过系统「文件」选择器或直接粘贴导入；主机指纹首次信任（TOFU），指纹变化时拒绝建连并弹窗核对。
- 「保存并测试连接」会真实登录一次服务器，失败原因原样显示；支持使用一次性 `ppt2.` 令牌配对，令牌失效或设备被撤销时提供就地重新配对入口。
- 可选直连：选择「直连优先」时，自动用 SSH 主机名或 IP 填写可编辑的 `wss://...:9443/v1/racp/ws` 地址。经可信 SSH 授权、证书固定与 `hostId` 核对后优先使用 WSS，遇到可回退的传输故障时使用 SSH。

### 安装与升级

- 从手机把 PI-adaptor 安装到空服务器：按服务端 `uname -m` 选择 `linux-x64` / `linux-arm64` 发布包、校验 SHA-256、解包并原子切换 `~/.pi-adaptor/current`。
- 引导安装选择与当前 PI-IOS 兼容的最新稳定版。PI-adaptor 发布说明可用独立一行 `<!-- pi-ios-min-version: 0.1.8 -->` 声明最低 App 版本。没有声明时，最低 App 版本与 Host 版本相同。无法拉取线上发布清单时，回退到客户端内嵌摘要校验的 PI-adaptor `0.1.7`。
- 安装时可一并配置直连参数；未请求配置直连时，保留现有服务的直连设置，不会在新装时默认开启直连。安装会自动生成并启动 `pi-adaptor.service`（systemd user unit），支持失败重试、重新授权 sudo、强制重装以及查看 `.bootstrap` 安装日志。
- 安装前检查磁盘版本和 systemd 服务的运行版本（通过当前服务实例的启动日志核实，无法确认版本时会提示并暂停安装）。

### 项目与会话

- 项目页只列项目，点项目查看会话，右上角「…」管理项目。侧边栏支持搜索，长按会话可置顶、归档或删除，置顶会话可拖拽排序。
- 已配对且有可恢复记录时，启动后回到上次会话。侧栏「新建任务」先在当前会话的项目中新建会话；未打开会话时使用上次选择或唯一可用的项目，无法确定时先选项目。只有点发送才开始执行。
- 会话内流式运行 turn，支持 Markdown 富文本渲染、图片附件（从相册选择最多 10 张 JPEG / PNG / WebP）、排队发送与取消、运行中中断。
- 会话与权限选项按 Host 握手声明展示。当前 Host 支持 `agent`、`ask` / `auto`；不支持 Plan 执行，历史 Plan 会话须先切回 Agent。模型与思考档位可独立切换。
- 工具审批卡固定显示「拒绝 / 允许一次」。「…」内的「本会话允许」需要再次确认。超大参数须分片读取、审阅后再放行。Plan / Goal 契约审批保留批准和驳回。
- 工具调用按轮次折叠，大结果按有界预览展示；支持长历史分页加载、阅读位置记忆与完整正文复制。

#### 会话体验

- **默认设置**：在「设置 → 本机偏好 → 会话默认设置」为当前服务器选择默认模型和「每次询问」或「全自动」。只影响新会话；未设置或服务器不允许全自动时使用「每次询问」。
- **列表状态**：侧栏和项目页统一显示空闲、运行中、待处理或排队中；支持 `sessionActivity` 的 PI-adaptor 会推送变化，不用先打开会话。离线时显示「状态未同步」。
- **会话目录**：服务器支持 `sessionPagination` 时，App 分页读取同一份目录快照。只有收齐全部会话且没有重复 ID，才会用新目录更新本机记录。
- **任务中心**：侧边栏和项目页右上角的清单按钮都可进入。PI-adaptor 0.1.6 及以上版本开启 `taskHistory` 后，按「需要处理、进行中、最近结果」分组。在线点待审批或执行中的任务直接回会话，已结束的任务打开对应报告。下拉可刷新。旧 Host 仍显示活跃会话和本次启动后收到的最多 50 条结果。空闲不代表任务成功。
- **Token 活动**：从任务中心顶部或会话的「任务用量」进入，按服务器查看每日热力图、每周用量和累计总量。按本机时区的任务结束日统计，显示输入、输出和缓存读写。PI-adaptor 0.1.7 起独立记录用量，删除会话或项目后仍保留统计。重连时按轮次去重补齐。旧版服务器仅能统计本机已收到的用量。
- **发送确认**：如果服务器提示上次提交的回执已过期或结果未知，App 会保留草稿。先核对会话记录，确需重发时点「已核对记录，允许下次作为新指令发送」，再点发送。
- **输入**：空输入框显示「输入任务…」，正文支持多行。点「＋」添加图片、引用文件或使用服务器支持的工具。点输入框下方的模型和思考档位可打开会话配置。
- **补充当前任务**：执行期间输入文字，点「＋ → 补充当前任务」，PI-adaptor 会在同一轮的下一次模型推理前交给 Agent。不会取消正在执行的工具，也不会跳过审批。「排队」会排入下一轮。补充需要 PI-adaptor 支持 `turnSteering`。
- **任务用量与阶段**：点会话右上角「… → 任务用量」查看本轮请求、输入、输出、缓存读写、累计用量和上下文估算。展开工具组可查看实际执行耗时，不含审批等待。需要 Host 支持 `turnProgress`；旧历史缺失计时或模型不报用量时不推算费用。
- **单任务预算**：在输入框「＋ → 设置任务预算」设置模型请求次数、总 Token 或执行秒数，留空的项不限制。只约束下一次普通发送（含排队发送），不改变进行中的任务、引导、标题生成或草稿增强。时间从启动执行计起，含重试和审批，不含排队。Token 按模型返回值核算，最后一次请求可能超额，不能作为硬性费用上限。超限停止当前任务，不回滚已执行操作。需要 `turnBudget`。
- **复制和分支**：长按消息可复制完整原文；长按已保存的用户消息或回复，选择「从这里创建分支」，从这条消息（含）创建并打开新会话，原会话不变。分支需要 `sessionBranches`。
- **手动压缩**：空闲时通过「… → 压缩上下文」确认，使用当前模型生成摘要，保留原始历史。压缩期间可中止，不会把输入框草稿当作消息提交。需要 `manualCompaction`。
- **服务器文件**：在草稿末尾输入 `@` 加文件名或相对路径，也可以从「＋ → 引用项目文件」搜索当前注册项目。点文件可预览前 64 KiB UTF-8 文本，点「引用」只插入带引号的相对路径，不自动发送文件内容。Agent 读取文件仍遵循会话审批策略。需要 `projectFiles`。
- **提示词增强**：点「＋ → 优化提示词」，用当前会话配置的模型和内置指令改写草稿。只提交草稿文字，不附带历史或附件；可预览、替换或保留原文，不会自动发送。需要 PI-adaptor 支持 `promptEnhancement`。
- **会话加载**：选择会话后先进入页面，有本机预览时先显示；新版 PI-adaptor 会复用未变化的历史解析结果。若回复超出内联预览大小，点「查看完整回复」按需读取原文并渲染。
- **Markdown 表格**：宽表可左右滑动。单元格支持自动换行和 `<br>` 显式换行，行高随字号和该行最高的单元格调整。
- **数学公式**由 SwiftMath 在本机排版。会话正文和「查看完整回复」都支持行内公式（`$x^2$`、`\(x^2\)`）和独立公式（`$$…$$`、`\[…\]`）。宽公式可左右滑动，复制整条回复会保留 LaTeX 源码。

### 锁屏后如何查收任务

任务历史、回执查询和报告需要 PI-adaptor `0.1.6` 或更新版本。锁屏提醒需要另行配置 Bark。

1. 在「每次询问」会话发送指令，确认任务中心已显示本轮后即可锁屏。服务器独立执行；执行预算包含等待审批的时间。服务器进程意外重启可能使结果变成「未确认」，不会自动重跑。
2. 如果断网时没有收到回执，重连或回到前台会用原提交标识只读查询。「提交待确认」不代表没执行。先核对会话，避免换键重发。核对入口可恢复原草稿、已上传附件的引用和预算，不会覆盖新编辑。服务器上的附件可能已过期。
3. 可选锁屏提醒默认关闭。安装 Bark 并允许通知；在「设置 → 本机偏好 → 任务提醒 → 通知通道设置」查看设备 ID，按 [服务器配置说明](apps/pi-adaptor/README.md#optional-task-reminders) 绑定当前配对设备，重连后开启「锁屏通知」。Bark 是第三方服务，不是 PI-IOS 原生推送。链接仅定位，切换服务器需要确认；如果只打开了 Bark，请手动打开任务中心。
4. 审阅工具和参数后可拒绝或允许一次。「本会话允许」会授权后续同名工具，不限于眼前参数。设备已处理、版本变化或过期时请核对服务器现状。
5. 打开对应轮次的「任务报告」。文件清单是注册 Git 工作区执行期间的元数据变化，不能认定全由 Agent 修改。首版只核验可识别的 Vitest JSON 和同一工具退出码，未确认不等于通过或没跑。Token 只统计本轮模型上报值。最近打开的 20 份报告、任务索引和本机验收标记加密保存，离线只读。
6. 「继续修改」回到原会话，不自动发送；新消息默认接在最新历史后，也可从已保存的消息创建分支。「确认完成」是可撤销的本机标记，不会提交、部署、中止其他任务或归档会话。

真机验收需在授权的隔离设备上分别验证：收到回执后锁屏、断开原连接、收到审批提醒、解锁核对后允许一次、再次锁屏收到终态提醒、打开同轮报告。检查工具只执行一次；再验证拒绝、过期、超时、撤销配对和关闭通知。模拟器或 Bark 的 HTTP 成功响应不能证明锁屏实际送达。

### 模型服务

- 支持 4 种线路协议预设：`OpenAI Chat Completions`（`openai-completions`）、`OpenAI Responses`（`openai-responses`）、`Anthropic Messages`（`anthropic-messages`）、`Google Generative AI`（`google-generative-ai`）。`http://localhost:8080` 指运行 PI-adaptor 的服务器本机。远程 HTTP 模型服务由管理员在 PI-adaptor 的 `allowedHttpProviderOrigins` 中按地址和端口开启。
- 从服务器探测可用模型，显示并可编辑 context、最大输出与思考档位；支持导入 / 删除 Host v2 provider 与管理默认模型。
- 设置 → 服务器 → 模型服务 → 高级设置内可查看服务器记录和模型元数据。模型目录内置 `https://models.dev/api.json` 快照，可手动更新到本机缓存；更新只影响之后获取或导入模型的默认参数，不改写已保存的模型配置。
- provider API Key 只存本机 Keychain。导入、发送、探测或显式提示词增强需要密钥时随请求一次性传给 Host，服务端不落盘。

### 能力

- **全局 Skill**：查看 PI-adaptor 已安装的全局 Skill，支持从 Git 或本地路径安装，以及删除服务端安装副本。

### 离线、通知、日志与本机

- **加密离线缓存**：使用 AES-GCM 逐列加密会话正文、草稿、审批参数与标题后写入本机 SQLite（密钥存 Keychain）；可在设置中配置每会话缓存上限（100 / 200 / 500 / 1000 轮），离线时明确标注只读状态。
- **断线恢复**：重连期间保留当前实时会话视图；连接断开后按 1s/2s/4s/8s 退避重连（上限 30s）。直连优先时，仅传输故障会自动回退 SSH 一次，回退后保持 SSH 直到新的连接意图或手动重试直连。
- **本地运行日志**：支持开启 / 关闭日志、切换日志等级与时间格式、合并预览磁盘与内存日志、导出分享及清空本机记录。
- **任务提醒与本机设置**：「任务提醒」可分别设置锁屏通知与返回 App 时的本地提醒；「外观」可同时设置明暗模式和配色方案。

---

## 架构

```mermaid
flowchart LR
    subgraph Phone["iPhone · PI-IOS"]
        UI["SwiftUI<br/>服务器 / 项目 / 会话 / 日志 / 设置"]
        Core["PIiOSCore<br/>RACP 2.0 报文 · 会话归约<br/>加密缓存 · bootstrap"]
        Net["PIiOSNet<br/>直连 WSS · 证书固定<br/>SSH 隧道 · 双通路回退"]
        Cache[("离线缓存<br/>SQLite + AES-GCM")]
        Keychain[("Keychain (ThisDeviceOnly)<br/>SSH 凭证 · 主机指纹 · 设备令牌<br/>TLS 指纹 · provider Key · 缓存密钥")]
    end

    subgraph Linux["Linux 服务器"]
        SSHd["sshd<br/>安装 · 配对 · 隧道 · 诊断"]
        subgraph Adaptor["PI-adaptor · Node 22 单进程"]
            Direct["原生 HTTPS/WSS<br/>可选 · 自签证书 · 默认 9443"]
            Loopback["loopback WS<br/>127.0.0.1:端口"]
            Service["HostService<br/>RACP 2.0 · 会话 / 轮次 · 审批<br/>事件游标 · 幂等 · Skill / 扩展"]
            Agent["Agent 运行时<br/>pi-coding-agent · 工具执行"]
            Store[("~/.pi-adaptor<br/>data · agent · logs · run<br/>releases · current · tls")]
        end
    end

    Model["模型 API"]

    UI --> Core
    Core --> Cache
    Core --> Net
    Keychain --- Net
    Keychain --- Cache
    Net <-->|"WSS + Bearer pdt2"| Direct
    Net <-->|"SSH 隧道 / 安装 / 升级"| SSHd
    SSHd -->|"direct-tcpip"| Loopback
    Direct <--> Service
    Loopback <--> Service
    Service <--> Agent
    Service <--> Store
    Agent <--> Store
    Agent -->|"HTTPS"| Model
```

### 客户端分层

| 层 | 职责 |
|---|---|
| `PI-IOS`（SwiftUI） | 根页与抽屉导航、服务器 / 直连 / 安装配置、项目与会话流、审批与媒体附件、模型 / Skill / 日志与本机设置 |
| `PIiOSNet` | 直连 WSS（TLS 指纹固定、`Bearer` 设备令牌）、SSH 传输与 `direct-tcpip`（基于本地 vendored `swift-nio-ssh`，补充 RSA 密钥支持）、双通路选择与一次回退、重连退避、bootstrap 安装 |
| `PIiOSCore` | RACP 2.0 报文、会话与工具卡归约、AES-GCM + SQLite 离线缓存、bootstrap 状态机、provider 与模型分组、日志与本地通知策略 |

### Host

PI-adaptor 是 Node 22 + TypeScript 的 Host。`0.1.7` 安装包使用 `@earendil-works/pi-coding-agent@1.11.0` 执行模型调用与工具。
任务阶段、预算、手动压缩和文件接口需要 PI-adaptor `0.1.5` 或更新版本。App 根据握手能力显示入口，不会在旧 Host 上静默去掉预算执行。
进程内只有一套 `HostService`：RACP 2.0 方法、会话与轮次、审批门禁、事件游标、幂等、媒体附件、Skill 与扩展目录、设备与权限。
对外有两个监听：

- 回环明文 WS：`127.0.0.1` 上的可配端口，只经 SSH `direct-tcpip` 访问；
- 可选原生 HTTPS/WSS（默认关闭）：使用显式配置的 host 与固定端口（默认 `9443`），自签证书，只接受有效 `pdt2.` 设备令牌。

两条通路共享同一 `hostId`、设备库、事件与业务状态。数据、日志、release 与证书都在 `~/.pi-adaptor`，与旧版 `~/.pi-desktop` 完全隔离。

### 设计要点

- **双通路，同一业务**：直连优先时日常流量走 WSS；只有传输故障才自动回退 SSH，且每个连接意图最多一次。回退后保持 SSH，新的连接意图或用户主动重试才重新评估直连。安装、配对、升级、端口探测与服务状态检查仍按需走 SSH。
- **直连信任不靠网站 CA**：服务端用 OpenSSL 生成单张自签叶证书；iOS 固定完整证书 DER 的 SHA-256，并校验有效期、SAN 与认证后取得的 `hostId`。证书或 pin 变化必须重新经可信 SSH 授权，不做热轮换。
- **协议是 RACP 2.0.0**：路径 `/v1/racp/ws`，WebSocket 子协议统一为 `pi-racp.v2.jsonrpc`，单条控制帧上限 1 MiB。除 `connection/initialize` 与 `connection/pair` 外，所有请求均需携带有效 `pdt2.` 设备令牌。
- **密钥边界**：SSH 凭证、主机指纹、设备令牌、直连证书指纹、provider API Key 与离线缓存加密密钥只存 iOS Keychain；provider Key 随请求一次性传给 Host，校验或使用后即丢弃、不落盘；TLS 私钥只留在服务器（`0600`）。
- **断线可恢复**：重连按 1s/2s/4s/8s…30s 退避；按持久事件游标续传，游标失效则重建快照；离线退回加密 SQLite 缓存。

### 模型 Key 流向

```mermaid
flowchart LR
    subgraph Phone["iPhone · PI-IOS"]
        Form["模型服务表单<br/>API Key 输入"]
        KC[("Keychain<br/>dev.piios.providerkey")]
        Send["发送 turn / 增强草稿"]
        Probe["模型探测"]
        Delete["删除 provider"]
    end

    subgraph Host["PI-adaptor · Linux 服务器"]
        RACP["HostService<br/>turn/start · session/enhance-prompt · provider/discover"]
        Mem["仅本次请求内存"]
        Agent["Agent 运行时"]
        Meta[("providers.json<br/>仅元数据")]
    end

    Model["模型 API"]

    Form -->|"导入 / 编辑成功后写入"| KC
    KC -->|"按 hostUUID + providerId 读取"| Send
    Delete -->|"删除对应记录"| KC
    Send -->|"RACP · turn/start 或 session/enhance-prompt"| RACP
    Probe -->|"RACP · provider/discover"| RACP
    RACP --> Mem
    Mem --> Agent
    Agent -->|"HTTPS · 模型调用"| Model
    RACP -.->|"create / update 仅写元数据"| Meta
```

正常流程下，模型 API Key 只存 iOS Keychain（`dev.piios.providerkey` 服务下按服务器与 provider 隔离，`ThisDeviceOnly`、不参与 iCloud 同步），不写入 `state-v1.json`；发送消息或请求增强时按当前会话的 provider 读取一次，连同服务和地址绑定随对应的 RACP 请求传给 Host。Host 的 `ProviderStore` 只保存 provider 元数据，`create` / `update` 收到的 `apiKey` 校验后丢弃；旧版 `~/.pi-adaptor/data/providers/secrets/` 会在启动时清理。模型探测 `provider/discover` 同样只在请求内携带临时 key。`providerSeedFile` 仅用于测试 / bootstrap，会在服务器保留明文 key，生产不要启用。换设备时 Keychain 不会同步或迁移，需要在新设备上重新填写。

---

## 项目结构

| 路径 | 内容 |
|---|---|
| `apps/ios/PI-IOS/` | SwiftUI 客户端主工程（视图、状态管理、Keychain、离线缓存适配、日志与通知） |
| `apps/ios/PIiOSKit/` | Swift Package：领域层 `PIiOSCore`、传输层 `PIiOSNet` 与本地 vendored `Vendor/swift-nio-ssh` |
| `apps/ios/PI-IOSTests/` | iOS App 单元测试 |
| `apps/ios/PI-IOSUITests/` | 离线夹具 UI 回归套件与视觉验收截图夹具（`VisualReviewUITests`） |
| `apps/ios/scripts/` | 未签名 IPA 打包脚本（`build-unsigned-ipa.sh`）等 |
| `apps/pi-adaptor/` | **PI-adaptor**（git submodule）：Node 22 + TypeScript Host，独立仓库 [RuidongWang/PI-adaptor](https://github.com/RuidongWang/PI-adaptor) |
| `apps/pi-adaptor/host-release.json` | Host 发布坐标（版本、tag、各平台摘要），随 submodule commit 固定 |
| `scripts/` | 串行构建（`pi-build.sh`）、测试（`pi-test.sh`）、全量验证（`pi-verify-all.sh`）、版本一致性门禁（`check-host-release-consistency.py`）与密钥扫描（`check-secrets.sh`） |
| `assets/` | App Logo 与演示截图（`assets/demo/`） |
| `server/` | 遗留 `pi-host` 打包脚本（存档，不参与 PI-adaptor 发布） |

### PI-adaptor 子模块

仅发布客户端修复时，更新 Xcode 的版本号、构建号和 `PIAdaptorRelease.clientReleaseVersion`，保留已验证的服务端版本、子模块指针及安装包摘要。

```sh
# 首次克隆
git clone --recurse-submodules https://github.com/RuidongWang/PI-IOS.git
# 已有克隆或拉到新的 submodule 指针后
git submodule update --init --recursive
```

PI-IOS 只依赖 PI-adaptor 的接口契约与发布包布局：RACP 2.0 协议（`apps/pi-adaptor/docs/api/pi-adaptor.md`，配 machine schema 与 golden）、direct / SSH 双通路增量契约（`apps/pi-adaptor/docs/api/direct-racp-ssh-fallback.*`）和发布包布局（`apps/pi-adaptor/host-release.json` + `apps/pi-adaptor/scripts/install.sh`）。子模块固定的 commit 同时决定 Host 版本与 App 的 `PIAdaptorRelease` 常量；升级 Host 时先在 PI-adaptor 仓库发版，再更新本仓库的子模块指针。CI 与发布门禁（`scripts/check-host-release-consistency.py`）要求子模块已初始化。

---

## 快速开始

### 运行 App

```sh
open apps/ios/PI-IOS.xcodeproj
```

选择 `PI-IOS` scheme 和 iOS 17+ 模拟器或真机运行。首次进入设置页，点「添加服务器」录入 SSH 凭证。

### 本地起一个 PI-adaptor

```sh
git submodule update --init apps/pi-adaptor
cd apps/pi-adaptor
pnpm install --ignore-scripts
pnpm start -- --pair        # 打印一次性配对令牌（ppt2.…）
```

默认数据都在 `~/.pi-adaptor`。配对令牌可直接在 App 的「服务器 → 一次性配对令牌」中使用。

### 环境要求

- **iOS 客户端**：macOS 14+、Xcode（含 iOS 17+ SDK）。
- **离线回归**：需要可用的 iOS 模拟器，以及支持 `openssl x509 -checkip` 的 OpenSSL。若 macOS 默认使用 LibreSSL，请将 OpenSSL 3 的 `bin` 目录放在 `PATH` 中的 `/usr/bin` 之前。
- **PI-adaptor**：Node ≥ 22.19.0、`pnpm`。
- **服务器**：可 SSH 的 Linux（`x86_64` / `arm64`），能访问模型 API；启用直连时还需放行配置的 TLS 端口（默认 `9443`）。

---

## 构建与测试

```sh
# 单例（Host / SwiftPM / 状态文件 / App 或 UI）
python3 scripts/pi-one.py test/serial-queue.test.ts -t 'runs submissions in order and continues after a rejected job'
python3 scripts/pi-one.py HostV2WireTests/testMethodInventoryIncludesEveryV2Family
python3 scripts/pi-one.py state
python3 scripts/pi-one.py PI-IOSUITests/UIRegressionSuiteTests/testG01EmptyState

bash scripts/pi-build.sh
bash scripts/pi-verify-all.sh --all  # 全量离线回归

git config --local core.hooksPath .githooks  # 可选：提交前检查暂存区，与 CI 一致

# 历史 Bug 随机回归，每次生成新种子并打印完整重放命令
python3 scripts/test-historical-regressions.py

# 固定输入重放，可选 --suite host、kit、simulator 或 tooling
python3 scripts/test-historical-regressions.py --seed 17 --cases 128 --ui-cases 3 --install-cases 2

# 构建未签名 Release IPA（输出至 apps/ios/build/ipa/PI-IOS.ipa）
zsh apps/ios/scripts/build-unsigned-ipa.sh

# 发布一致性校验与敏感信息扫描
python3 scripts/check-host-release-consistency.py
bash scripts/check-secrets.sh
```

---

## 使用 Demo

以下截图来自 App 的视觉验收夹具，页面中的服务器、项目、模型和会话均为演示数据。

### 连接与设置

| 添加服务器 | 安装 PI-adaptor | 切换 Host | 设置 |
|---|---|---|---|
| <img src="assets/demo/server-setup.webp" alt="添加服务器" width="180"> | <img src="assets/demo/host-install.webp" alt="安装 PI-adaptor" width="180"> | <img src="assets/demo/host-switcher.webp" alt="切换 Host" width="180"> | <img src="assets/demo/settings.webp" alt="设置" width="180"> |

### 项目与会话交互

| 项目与会话 | 项目详情 | Markdown 回复 | 工具调用展开 |
|---|---|---|---|
| <img src="assets/demo/projects.webp" alt="项目与会话" width="180"> | <img src="assets/demo/project-detail.webp" alt="项目详情" width="180"> | <img src="assets/demo/markdown-reply.webp" alt="Markdown 回复" width="180"> | <img src="assets/demo/tools-expanded.webp" alt="工具调用展开" width="180"> |

### 审批、模型与 Skill

| 审批工具调用 | 全局 Skill | 模型服务 | 模型服务详情 |
|---|---|---|---|
| <img src="assets/demo/tool-approval.webp" alt="审批工具调用" width="180"> | <img src="assets/demo/skills.webp" alt="全局 Skill" width="180"> | <img src="assets/demo/model-services.webp" alt="模型服务" width="180"> | <img src="assets/demo/model-provider-detail.webp" alt="模型服务详情" width="180"> |

---

## 鸣谢

- <https://github.com/vastsa/PI-Desktop>
