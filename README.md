<p align="center">
  <img src="assets/logo.png" alt="PI-IOS" width="180">
</p>

# PI-IOS

> **手机是遥控器，服务器是工作台。**

PI-IOS 是一个 iOS 原生客户端（iOS 17+，当前版本 `0.5.0`），用来遥控运行在自己 Linux 服务器上的 **PI-adaptor** Agent Host。请配合 PI-adaptor `0.5.0` 使用。持续任务发出后，可以在同一轮修改目标、验收条件和预算。

模型请求、工具执行与文件读写都发生在服务器侧；手机只负责「看」「批」「发消息」「配置」。
SSH 凭证、主机指纹、设备令牌、直连证书指纹、模型 API Key 与离线缓存密钥只存本机 Keychain（`ThisDeviceOnly`，不参与 iCloud 同步）。
目标机器是一台空 Linux 服务器：添加 SSH 凭证后，安装、配对、升级都可以直接在手机上完成。

---

## 功能

### 导航、工作台与多服务器

- **底部原生四标签导航**：采用「工作台 / Bots / 项目 / 设置」单手导航结构，工作台标签自动展示待审批数量角标；进入会话后自动隐藏底栏，支持系统左边缘右滑返回。
- **工作台驾驶舱**：一屏聚合待审批快速处置卡（支持首页直接「允许一次 / 拒绝」）、进行中任务、多主机快捷切换条（展示其余主机的离线缓存与待审批数）以及置顶 / 最近会话；支持搜索、长按置顶 / 归档 / 删除及置顶拖拽排序，并提供「新建任务」快捷入口。
- **3 步引导接入向导**：首次添加服务器支持「连接主机 → 部署服务 → 配置模型」线性向导，可一键解析剪贴板中的 `ssh user@host -p port` 命令。
- **SSH 与可选直连**：支持 SSH 密码或 OpenSSH 私钥认证（`ssh-ed25519`、`ecdsa-sha2-nistp256/384/521`、`ssh-rsa` 及带口令私钥），支持系统「文件」导入或粘贴；主机指纹首次信任（TOFU），变化时拒绝建连并弹窗核对。「保存并测试连接」会真实登录验证；支持一次性 `ppt2.` 令牌配对及令牌失效 / 撤销后的就地重配。选择「直连优先」时自动填充可编辑的 `wss://...:9443/v1/racp/ws`，经 SSH 授权、证书固定与 `hostId` 核对后优先走 WSS，遇到可回退的传输故障自动回退 SSH。
- **服务诊断**：设置页顶部展示连接状态与当前服务版本，折叠的「高级诊断」提供 `systemd` 服务状态、最近错误、运行版本一致性检查及当前服务返回的 Pi 版本展示。

### Bots 工作空间

从「设置 → 角色与团队」维护共享库，无需先选择项目。支持 `workspaceHostShared` 的主机在首次启动时合并旧设备的 Bots 数据。所有已配对的所有者设备共享角色、团队、默认设置与用量，也能查看同一项目的讨论、任务、记忆和待审批操作。私聊指与单个助手的讨论，同一主机的其他所有者也能查看。不同项目的讨论、任务、文件、记忆和授权仍各自独立。模型密钥由各设备在需要时提供。

1. **创建助手**　进入「Bots → Pi」私聊，和首席讨论助手的职责、输入、输出和限制。点「一键创建」直接添加到共享库，也可以先预览再编辑。分析会将本次私聊最近最多 24 条已发送的消息（合计最多 24,000 个 UTF-16 单元）和共享库中最多 64 个助手名称发给所选模型，不读取其他讨论、草稿或记忆。遇到同名助手时先改名，生成期间有新消息时需重新分析。
   - **股票投研**　在「导入模板 → 精选模板」选择股票研究员、财报分析师、技术面分析师、风险评估师，或一键导入四人股票投研组。请提供带日期、币种、单位和来源的财报、公告或行情数据。模板没有实时行情或交易接口。
   - **通用模板**　保留研究助理、写作助手、数据分析师、产品策划及简报编辑组。外部单人 JSON、PiBot v3 清单和受支持的压缩包需预览后导入。只导入角色文本、技能文本和成员关系。
   - **独立模型**　在「设置 → 角色与团队」或「Bots → 管理 → 角色与团队」点选任意助手（含首席），在「助手模型」中选择服务商、模型和支持的思考强度后保存。也可以长按首页头像，或从私聊、群聊的「讨论设置」点选成员。将服务商改回「跟随默认」即可取消专用模型。
   - **生效范围**　后续私聊、群聊指定回复、首席创建助手及新任务按各助手的配置执行。同一团队可使用不同模型服务。仅修改模型时现有话题可继续使用，历史消息、已保存任务和例行计划保留当时的模型。需要更新旧任务时可编辑并选择「采用最新成员配置」，确认后重新规划。闲时复盘仍只使用「运行配置」中单独授权的复盘模型。
   - **服务与用量**　切换服务后，后续请求会把相关对话上下文或任务材料发送至新服务。服务地址变更、模型下架或缺少密钥时先重新配置，不会自动回退至其他服务。助手模板不携带服务绑定或密钥。
2. **私聊和群聊**　点助手头像继续私聊。新建群聊后可 @ 指定成员，默认由群首席回答。普通讨论默认可读取和搜索项目代码，可在「讨论设置」按话题关闭。点「派任务」或从一条消息发起委托，填好目标后可直接点「立即开始」，也可先存草稿或只生成计划。群聊中每位助手都有自己的实时气泡，可查看分工、工具活动、验证证据、返工意见和交付差异。私聊历史和私有记忆不会自动转发给团队。
3. **选择执行方式**　单独指派只调用一位助手，检查文本规则后由用户验收。首席分工按专长选人，固定分工沿用团队成员顺序。双人团队由一人撰写、另一人审查。三人起增加独立验证。四人起可并行撰写，合并阶段统一修改文件。
   - **主机默认设置**　在「Bots → 管理 → Bots 任务默认预算」设置新任务的工具、审批、交付和预算。初始预算为 15 次模型请求、64,000 Token、900 秒和 2 次返工。工具调用后继续请求模型也会计数。已保存的任务与例行计划保留原配置。
   - **工具与审批**　默认「仅读代码」。选「纯文本」可停用项目工具。选「代码修改与测试」并使用直接交付后，助手可请求编辑、写入或执行命令。默认逐次询问，可拒绝、允许一次或在本次任务内允许同类工具。任务级允许对其他成员也生效。命令以主机用户权限执行，可能影响项目外的文件或网络。只在信任项目和命令时使用自动审批。
   - **完全权限**　支持 `workspaceFullAccess` 的主机可在「工具权限」选择「完全权限」。直接交付时，执行助手可以用主机服务用户的权限读写项目外的文件并运行命令，无需逐次审批。切换到此模式会放行该任务中仍有效的待批操作。若当前执行步骤只有只读工具，会保留已完成的步骤，在剩余预算内重启当前步。切回普通代码模式后恢复此前的审批设置。普通讨论、只规划、并行分析和独立审查不开放写入。副本交付期间仅提供只读工具。授权不会提升操作系统权限，文件工具仍会拦截主机私有目录和常见凭据路径。命令可访问主机用户有权使用的资源，不能把子进程当作系统沙箱。项目外改动请结合工具记录核对，项目 Diff 只覆盖当前仓库。
   - **四项不限**　请求次数、累计 Token、执行时长和返工次数均可分别设为「不限」，也可点「全部不限」。关闭返工不限后恢复原来的 0 至 5 次，0 表示禁止自动返工和手动退回。旧主机仅支持前三项不限时会显示「三项不限」。新建任务可单独调整，点「使用默认预算」可重新载入默认值。不限时仍统计用量，可能持续产生费用。模型、交付大小和自动委托授权限制继续生效。
   - **运行中调整**　在任务详情点「编辑」可改目标、验收条件、成员、模型、工具、审批、交付和预算。仅调预算或策略时保留步骤，已消耗的用量继续累计。改目标、验收条件、成员、模型或文件路径会停止旧尝试，等待重新确认。自动委托执行中要先暂停才能增加预算或提升权限。暂停或取消不会回滚工具已执行的操作。
4. **验收和退回**　团队分别验证和审查同一份交付物。支持 `heading:`、`contains:`、`excludes:` 和 `jsonKey:` 文本规则。可填写意见退回，重新开始后会再次检查。人工退回和自动返工共用计数。只改预算保留进度，修改目标、验收或执行配置会使旧审批失效。长任务可在「步骤与证据」中加载更早步骤，分享报告包含已加载的记录。
5. **闲时复盘**　进入「Bots → 管理 → 闲时复盘 → 复盘范围」，为每个助手和群组分别设置「闲时复盘」「持续进化」。编辑助手、团队或打开「讨论设置」也能调整。个人任务归对应助手，无指定团队的首席分工归项目首席，群内单独指派与团队任务归群组。同一团队下的群话题共用设置。
   - 打开复盘后可分析已交付、人工接收及失败的历史和新增任务。开启持续进化后还可提炼经验、生成改进稿。关闭复盘会暂停进化并保留偏好及原记录。只发送保存的目标、验收、交付文本与返工证据，不读取文件、聊天或记忆。
   - 升级时已有助手和团队保留原复盘范围。新建与导入的助手、团队默认关闭两项开关。复盘设置按项目保存，开启开关不会自动授权。
   - 在「运行配置」选择模型并确认项目授权。预设空闲 15 分钟后运行，授权 1 小时、1 次、每次 64,000 Token。时长、次数、单次 Token 可分别设为「不限」。空闲时间、服务商和系统限制仍有效。手机离线时可能持续计费。可随时撤销，主机服务重启后需重新授权。
6. **采用改进**　在任务详情比较原稿和改进稿，编辑建议后确认存入指定范围的记忆，供后续任务参考。也可创建独立的改进草稿，重新核对和验收。原任务的内容、审批和文件不会被改写。

#### 给一个 Bot 设置例行任务

1. 打开该助手的私聊，点右上角「… → 新建例行任务」。也可从「Bots → ＋ → 新建例行任务」选择「单个助手」。需要主机支持 `workspaceSoloRoutines`。固定团队仍默认生成定时待办，纯文稿可另行限时委托。
2. 设置任务名称、目标、首次触发时间和重复规则。默认每天执行，也可选择工作日（周一至周五）、每周或固定间隔。固定间隔可自定义分钟数，最短 15 分钟。主机按计划的执行时区触发，每周沿用所选日期的星期几。主机约每 15 秒检查到期计划，忙时可能延迟。同一计划不会同时运行两次，错过多个时段只补一次。
3. 确认模型、工具权限、每次预算和「结果通知」，点「创建并自动执行」。主机在线时，手机离线也能执行，可能产生模型费用。只看报告时建议使用「仅读代码」。选择「每次询问」时，写入和命令要等你审批。完全权限且允许直接修改时，主机会自行执行命令和写文件。
4. 成功的结果和失败原因都由助手发到绑定的私聊，无需逐次验收。私聊仅用来接收结果，定时请求不会自动带上聊天记录。同一主机的其他已配对所有者也可查看。点消息上的任务名称可核对执行记录，较早结果可在私聊中加载。
5. 每项计划都能单独静音。要在连接或重连时收到提醒，请点「开启本机任务提醒」并允许 iOS 通知。锁屏或离线时收取远程提醒需要另行[配置 Bark](apps/pi-adaptor/README.md#optional-task-reminders)。通知隐藏目标和结果正文，点按后打开相应私聊。
6. 在私聊的「… → 管理」或「Bots → 管理 → 例行任务」打开计划，点右上角「编辑」。可改名称、下次执行日期与时间、执行时区、重复规则、目标、验收条件、工具权限、审批、交付和每次预算。单人计划还可改结果通知。点「保存变更」并核对确认框，修改从下一次触发生效。也可从某次执行记录中的「管理例行任务」回到计划。
7. 支持编辑的主机会声明 `workspaceRoutineEdit`。编辑保留原计划、助手或固定团队、模型、交付文件、私聊和历史结果。已开始的任务沿用原配置。编辑已启用的单人计划时，由保存变更的设备重新授权后续执行。使用 API Key 的模型需本机保存匹配的密钥。编辑暂停中的计划不会启用它。团队计划编辑后，后续代跑需要重新委托。
8. 在计划详情可以暂停、重新启用或删除计划。暂停计划会取消正在进行的定时执行，已完成的工具操作不会回滚。主机重启后，无需密钥的计划继续生效。使用模型密钥的计划会暂停，点「重新授权并启用」后从下一次计划时间开始执行。中断的那一次会发出失败说明，不自动重做。

#### 立即执行一次

从「Bots → 管理 → 例行任务」或助手私聊的「… → 管理」打开计划，点「立即执行一次」。核对权限、预算和结果去向后点「确认执行」。主机需要支持 `workspaceRoutineRunNow`。例如，原计划每天 9 点执行，今天 8 点手动跑一次，9 点的计划照常保留。

- 启用和暂停中的计划都能手动执行。每次使用已保存的目标、验收条件、成员、模型、预算与工具策略。需要 API Key 时由本机提供，可能产生模型费用。手动执行不会更改计划的启用状态、时区、重复规则、下次时间或定时授权。
- 单个助手会在原私聊中发回标有「手动执行」的结果，沿用结果通知开关。固定团队直接开始协作，打开新的任务详情并照常验收，不占用限时委托次数。
- 同一计划已有任务在执行时可点「查看正在执行的任务」。若手动执行期间到达定时时间，主机会保留这次触发，等本次结束后再按原时间表处理。错过多个时段沿用合并规则。暂停定时计划不会停止独立发起的手动执行，如需中止，请在本次任务详情中取消。删除计划会停止它正在运行的手动任务。

**文件交付**　可从项目子目录选择非隐藏 UTF-8 文本文件，单文件上限 256 KiB。所选原文和工具读取的项目内容可能发送至模型。副本模式只读，验收时可为已有文件另存 `.proposal` 或明确选择覆盖。目标不存在时验收后新建文件。直接交付模式下，工具获准后就会执行改动。此类任务的最终验收只记录确认结果，不会用模型总结覆盖源文件。差异预览有长度限制，较大改动请在仓库内核对。

**本地联调**　在仓库根目录执行 `pnpm --dir apps/pi-adaptor exec tsx ../../scripts/test-bots-loopback.mjs` 可单独验证群聊并行推送、工具审批、运行中开启完全权限、文件验收、团队手动执行及委托次数和第二个配对身份的可见性。加上 `--solo` 则单独验证原地编辑计划、按新时间触发、读取临时项目文件、按新条件验收、私聊投递和通知定位，并核对启用或暂停时手动执行均保留原定时间。两种模式均复用现有 iPhone 16 Pro 模拟器，在临时目录启动仅监听本机的 PI-adaptor 和模拟模型服务，测试结束后删除临时项目。

### 安装与升级

- 从手机把 PI-adaptor 安装到空服务器：按服务端 `uname -m` 选择 `linux-x64` / `linux-arm64` 发布包、校验 SHA-256、解包并原子切换 `~/.pi-adaptor/current`。
- 引导安装选择与当前 PI-IOS 兼容的最新稳定版。PI-adaptor 发布说明可用独立一行 `<!-- pi-ios-min-version: 0.5.0 -->` 声明最低 App 版本。没有声明时，最低 App 版本与 Host 版本相同。无法拉取线上发布清单时，回退到客户端内嵌摘要校验的 PI-adaptor `0.5.0`。
- 安装时可一并配置直连参数；未请求配置直连时，保留现有服务的直连设置，不会在新装时默认开启直连。安装会自动生成并启动 `pi-adaptor.service`（systemd user unit），支持失败重试、重新授权 sudo、强制重装以及查看 `.bootstrap` 安装日志。
- 安装前检查磁盘版本和 systemd 服务的运行版本（通过当前服务实例的启动日志核实，无法确认版本时会提示并暂停安装）。

### 项目与会话

- **项目与会话管理**：项目页按项目浏览会话，右上角「…」管理项目；工作台支持跨项目搜索、置顶拖拽排序及快速新建任务（优先沿用当前或上次选择的项目，仅在点击发送后开始执行）。
- **实时对话与多模态**：流式运行 turn，支持 Markdown 富文本、表格、原生 LaTeX 数学公式、图片附件（相册选择最多 10 张 JPEG / PNG / WebP）、排队发送与取消、运行中中断。
- **能力按握手动态呈现**：会话与权限选项按 Host 握手声明展示（当前 Host 支持 `agent`、`ask` / `auto`；历史 Plan 会话须切回 Agent）。模型与思考档位可独立切换。
- **风险分级审批**：工具审批卡自动标识「只读 / 变更 / 高危」风险等级与人话摘要，固定显示「拒绝 / 允许一次」，「…」内的「本会话允许」需二次确认；多审批支持左右快切，超大参数须分片读取审阅后再放行；Plan / Goal 契约审批保留批准与驳回。
- **结构化工具产物与 Diff 着色**：工具调用按轮次折叠并汇总改动文件、命令数与执行耗时，大结果按有界预览展示；展开时对 Diff 输出做原生增删着色并支持跨行选中；支持长历史分页加载、阅读位置记忆与完整原文复制。

#### 会话体验

- **默认设置**：在「设置 → 会话默认设置」为当前服务器配置默认模型与「每次询问 / 全自动」权限策略。只影响新会话；未设置或服务器不允许全自动时使用「每次询问」。
- **列表状态**：工作台与项目页统一显示空闲、运行中、待处理或排队中；支持 `sessionActivity` 的 PI-adaptor 会实时推送状态变化，无需先打开会话。离线时标注未同步。
- **会话目录**：服务器支持 `sessionPagination` 时，App 分页读取同一份目录快照。只有收齐全部会话且没有重复 ID，才会用新目录更新本机记录。
- **任务中心**：工作台、项目页与会话页右上角入口均可进入。PI-adaptor `0.1.6` 及以上版本开启 `taskHistory` 后，按「需要处理、进行中、最近结果」分组；在线点待审批或进行中任务直达会话，已结束任务打开对应报告，支持下拉刷新。
- **Token 活动**　从「设置 → Token 活动」「Bots → 管理 → Token 活动」、任务中心或会话的「任务用量」进入。每日热力图、每周用量和累计总量合并统计会话与 Bots，可查看所选时段的 Bots 用量及全部输入、输出和缓存读写明细。
  - 会话按任务结束日统计。支持主机共享的 Bots 按同一主机所有项目的模型回执日期统计，包括私聊、群聊、助手设计、任务分工、返工、例行任务和复盘。日期均按本机时区换算。
  - 主机支持 `botsTokenUsage` 后开始记录 Bots 用量。缺失用量会标明未上报，预算预留、字节估算和无法核实的旧记录均不计入。删除会话、讨论或项目后保留统计，重连时自动补齐并去重。
- **发送确认**：如果服务器提示上次提交的回执已过期或结果未知，App 会保留草稿。核对会话记录后点「已核对记录，允许下次作为新指令发送」即可重发。
- **输入栏与快捷控制**：空输入框显示「输入任务…」，支持多行输入与系统输入法语音输入；点「＋」可添加图片、引用项目文件、设置任务预算或使用服务器能力。输入框下方左侧提供支持思考档位模型的单点快捷切换菜单，右侧模型胶囊仅显示模型名并可打开完整会话配置。
- **提示词增强**：输入文字后，发送键左侧自动浮现「提示词强化（✦）」按钮（也可从「＋ → 优化提示词」触发），用当前会话模型改写草稿。只提交草稿文字，不附带历史或附件，可预览替换或保留原文，不自动发送。需要 PI-adaptor 支持 `promptEnhancement`。
- **引导当前任务与排队**：任务运行期间输入文字，输入框上方自动浮现「引导当前任务 / 排队」操作条。选择「引导当前任务」会在同一轮下一次模型推理前交给 Agent，不中断当前工具也不跳过审批；「排队」会排入下一轮。需要 PI-adaptor 支持 `turnSteering`。
- **离线暂存草稿**：离线查看缓存会话时支持暂存草稿，重新联网并附着该会话后自动带回输入框。
- **任务用量与阶段**：点会话右上角「… → 任务用量」查看本轮请求、输入、输出、缓存读写、累计用量和上下文估算。展开工具组可查看实际执行耗时（不含审批等待）。需要 Host 支持 `turnProgress`。
- **持续执行**。点输入区的 **∞** 为下一条消息启用。支持 `persistentAutoPlan` 的 PI-adaptor 会用当前模型拆分任务、生成验收条件，未通过时在同一轮自动续跑。连续两次无进展会尝试重新规划，连续三次无进展会停止并保存检查点。点「持续执行」可补充验收条件、指定回答必须包含的原文，或改用同一服务商的其他规划和审查模型。仅支持文本生成时可开启纯文本模式。
- **修改已发送的持续任务**。点会话状态卡或排队行的「编辑」，可查看首次发送的原文，调整目标、验收条件、必含原文、规划和审查模型、思考设置及预算。点「核对变更」逐项比较修改前后，再点「应用」。预算按本轮已用量继续计算，正在执行的调用会继续。纯文本和原生持续推理需在启动前或暂停后切换。任务报告可查看原始内容和当前配置。在线编辑需要 PI-adaptor 支持 `persistentEditing`。
- **任务暂停与恢复**。手机离线时，服务器仍可执行任务或等待定时器和外部事件。点「暂停」保留检查点。恢复前请核对已有结果，确认后补充要求并发送。服务器意外重启后，结果未确认的任务也需要手动确认，已执行的操作不会撤回。
- **等待补充信息**。持续任务需要你做决定时，会弹出问题；关闭后，点状态卡或「恢复」可重新打开。选择一个选项或直接输入回复，点「填入回复，准备恢复」，核对后再发送。任务会沿用原目标和验收条件继续持续执行，无需再点 ∞。选项不代表工具授权，工具审批仍需单独确认。
- **运行时间和 Token 预算**。点输入框旁的「＋ → 持续执行设置」，顶部就是「本轮预算」。启用持续执行后，也可点「＋ → 设置任务预算」。持续任务默认运行 2 小时，最多使用 100 万 Token、发起 100 次模型请求。支持 `persistentUnlimitedBudget` 的服务器可逐项选择「默认」「自定义」「不限」，也可以点「全部设为不限」。按钮为灰色时，请更新 PI-adaptor 后重新连接。时间和 Token 都不限时，默认请求次数也不限，仍可单独设定次数。普通任务的空白项不限。
- **预算计量**。规划、执行、审查和重试共用本轮预算，等待与审批计时，排队不计时。不限时仍会统计用量并可能持续产生费用，审批、无进展保护和服务商限制依然有效。恢复任务前可重新设置预算。
- **复制、引用与分支**：长按消息支持复制完整原文、**引用追问**（将摘录带入当前草稿），以及对已保存消息选择「从这里创建分支」创建新会话（原会话不变，需要 `sessionBranches`）。
- **手动压缩**：空闲时通过「… → 压缩上下文」确认，使用当前模型生成摘要并保留原始历史，压缩期间可中止。需要 `manualCompaction`。
- **服务器文件**：在草稿末尾输入 `@` 加文件名或相对路径，或从「＋ → 引用项目文件」搜索当前注册项目。支持预览前 64 KiB UTF-8 文本，点「引用」仅插入带引号的相对路径，不自动发送文件内容。需要 `projectFiles`。
- **会话加载**：选择会话后先进入页面并优先展示本机预览；若回复超出内联预览大小，点「查看完整回复」按需读取原文并渲染。
- **Markdown 表格与数学公式**：宽表可左右滑动，单元格支持自动换行和 `<br>` 显式换行；行内公式（`$x^2$`、`\(x^2\)`）和独立公式（`$$…$$`、`\[…\]`）由 SwiftMath 本机排版，复制整条回复保留 LaTeX 源码。

### 灵动岛与锁屏查收任务

- **本地灵动岛与锁屏实时活动**：内置 `PI-IOSLiveActivity`（ActivityKit）扩展，任务运行中或等待审批时在灵动岛和锁屏实时呈现状态、步骤数与系统托管计时器，点按直达对应会话。
- **可交互本地通知**：App 返回前台或后台触发的审批与任务提醒支持直接跳转对应审批或工作台。
- **锁屏远端推送与任务报告**：任务历史、回执查询和报告需要 PI-adaptor `0.1.6` 及以上版本；离线 / 锁屏远端提醒需另行配置 Bark。

1. 在「每次询问」会话发送指令，确认任务中心已显示本轮后即可锁屏。服务器独立执行；执行预算包含等待审批的时间。服务器进程意外重启可能使结果变成「未确认」，不会自动重跑。
2. 如果断网时没有收到回执，重连或回到前台会用原提交标识只读查询。「提交待确认」不代表没执行，先核对会话避免换键重发；核对入口可恢复原草稿、已上传附件引用和预算，不覆盖新编辑。
3. 可选 Bark 锁屏提醒默认关闭。安装 Bark 并允许通知后，在「设置 → 本机偏好 → 任务提醒 → 通知通道设置」查看设备 ID，按 [服务器配置说明](apps/pi-adaptor/README.md#optional-task-reminders) 绑定当前配对设备，重连后开启「锁屏通知」。Bark 是第三方服务，不是 PI-IOS 原生推送。
4. 审阅工具和参数后可拒绝或允许一次。「本会话允许」会授权后续同名工具，不限于眼前参数。设备已处理、版本变化或过期时请核对服务器现状。
5. 打开对应轮次的「任务报告」。文件清单反映注册 Git 工作区执行期间的元数据变化；首版校验可识别的 Vitest JSON 与工具退出码，Token 统计本轮模型上报值。最近打开的 20 份报告、任务索引和本机验收标记加密保存，离线只读。
6. 「继续修改」回到原会话，不自动发送；「确认完成」是可撤销的本机标记，不会提交、部署、中止其他任务或归档会话。

真机验收需在授权的隔离设备上分别验证：收到回执后锁屏、断开原连接、收到审批提醒、解锁核对后允许一次、再次锁屏收到终态提醒、打开同轮报告。检查工具只执行一次；再验证拒绝、过期、超时、撤销配对和关闭通知。模拟器或 Bark 的 HTTP 成功响应不能证明锁屏实际送达。

### 模型服务

- 支持 4 种线路协议预设：`OpenAI Chat Completions`（`openai-completions`）、`OpenAI Responses`（`openai-responses`）、`Anthropic Messages`（`anthropic-messages`）、`Google Generative AI`（`google-generative-ai`）。`http://localhost:8080` 指运行 PI-adaptor 的服务器本机；远程 HTTP 模型服务由管理员在 PI-adaptor 的 `allowedHttpProviderOrigins` 中按地址和端口开启。
- 在「设置 → 模型服务」可从服务器探测可用模型，显示并编辑 context、最大输出与思考档位；支持导入 / 删除 Host v2 provider 与管理默认模型。
- 模型服务的高级设置内可查看服务器记录和模型元数据。模型目录内置 `https://models.dev/api.json` 快照，可手动更新到本机缓存；更新仅影响之后获取或导入模型的默认参数，不改写已保存配置。
- provider API Key 只存本机 Keychain。导入、发送、探测或显式提示词增强需要密钥时随请求一次性传给 Host，服务端不落盘。

### 能力与设置目录

设置页按「当前服务器」与「本机与诊断」两层收敛展示：

- **当前服务器**：服务器管理、模型服务、会话默认设置、全局 Skill（查看、从 Git 或本地路径安装及删除服务端安装副本）、Token 活动。
- **本机与诊断**：本机偏好（外观明暗与配色、离线缓存上限、任务提醒）、运行日志。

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
        UI["SwiftUI<br/>工作台 / 项目 / 会话 / 设置 / 灵动岛"]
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
| `PI-IOS`（SwiftUI） | 底部四标签与工作台驾驶舱、3 步接入向导、项目与会话流、风险分级审批与媒体附件、模型 / Skill / 日志与本机设置 |
| `PI-IOSLiveActivity`（WidgetKit） | 灵动岛与锁屏实时活动扩展（共享 `Shared/PITaskActivityAttributes.swift`） |
| `PIiOSNet` | 直连 WSS（TLS 指纹固定、`Bearer` 设备令牌）、SSH 传输与 `direct-tcpip`（基于本地 vendored `swift-nio-ssh`，补充 RSA 密钥支持）、双通路选择与一次回退、重连退避、bootstrap 安装 |
| `PIiOSCore` | RACP 2.0 报文、会话与工具卡归约、AES-GCM + SQLite 离线缓存、bootstrap 状态机、provider 与模型分组、日志与本地通知策略 |

### Host

PI-adaptor 是 Node 22 + TypeScript 的 Host。`0.5.0` 安装包使用 `@earendil-works/pi-coding-agent@1.11.0` 执行模型调用与工具。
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
- **密钥边界**　SSH 凭证、主机指纹、设备令牌、直连证书指纹、模型 API Key 与离线缓存加密密钥存放在 iOS Keychain。普通模型请求用完即丢弃密钥。单人例行计划、团队限时委托和闲时复盘可在授权期间将密钥暂存在主机进程的内存中。TLS 私钥只留在服务器（`0600`）。
- **断线可恢复**：重连按 1s/2s/4s/8s…30s 退避；按持久事件游标续传，游标失效则重建快照；离线退回加密 SQLite 缓存。

### 模型 Key 流向

Bots 会核对模型服务标识与地址。单人例行计划只接收所选助手需要的密钥，密钥不会进入工作空间数据库、事件或通知。暂停、删除、撤销授权设备的配对或主机重启会清除计划的密钥。已经发给模型的内容无法收回。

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
| `apps/ios/PI-IOS/` | SwiftUI 客户端主工程（工作台、项目、会话、设置、3 步接入向导、Keychain、离线缓存、日志、通知与灵动岛调度） |
| `apps/ios/PI-IOSLiveActivity/` | ActivityKit 灵动岛与锁屏实时活动 Widget 扩展 |
| `apps/ios/Shared/` | 主 App 与 `PI-IOSLiveActivity` 扩展共享的 ActivityAttributes 定义 |
| `apps/ios/PIiOSKit/` | Swift Package：领域层 `PIiOSCore`、传输层 `PIiOSNet` 与本地 vendored `Vendor/swift-nio-ssh` |
| `apps/ios/PI-IOSTests/` | iOS App 单元测试 |
| `apps/ios/PI-IOSUITests/` | 离线夹具 UI 回归套件与视觉验收截图夹具（`VisualReviewUITests`） |
| `apps/ios/scripts/` | 未签名 IPA 打包脚本（`build-unsigned-ipa.sh`）等 |
| `apps/pi-adaptor/` | **PI-adaptor**（git submodule）：Node 22 + TypeScript Host，独立仓库 [RuidongWang/PI-adaptor](https://github.com/RuidongWang/PI-adaptor) |
| `apps/pi-adaptor/host-release.json` | Host 发布坐标（版本、tag、各平台摘要），随 submodule commit 固定 |
| `scripts/` | 串行构建（`pi-build.sh`）、测试（`pi-test.sh`）、全量验证（`pi-verify-all.sh`）、版本一致性门禁（`check-host-release-consistency.py`）与密钥扫描（`check-secrets.sh`） |
| `assets/` | App Logo 与演示截图（`assets/demo/`） |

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

选择 `PI-IOS` scheme 和 iOS 17+ 模拟器或真机运行。首次打开后可通过「快速接入向导」或「设置 → 手动添加服务器」录入 SSH 凭证。

> 下载 GitHub Release 发布的未签名 IPA 时，由于安装包内置 `PI-IOSLiveActivity.appex` 灵动岛扩展，请使用支持同步重签嵌套扩展（`.appex`）的签名方式安装。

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
- **离线回归**：需要已有的 iPhone 16 Pro 模拟器，以及支持 `openssl x509 -checkip` 的 OpenSSL。若 macOS 默认使用 LibreSSL，请将 OpenSSL 3 的 `bin` 目录放在 `PATH` 中的 `/usr/bin` 之前。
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
bash scripts/pi-verify-all.sh --all  # 全量离线回归，含单 Bot 和团队跨端联调、视觉检查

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

### 工作台、连接与设置

| 工作台与多主机 | 添加服务器 | 安装 PI-adaptor | 设置 |
|---|---|---|---|
| <img src="assets/demo/host-switcher.webp" alt="工作台与多主机" width="180"> | <img src="assets/demo/server-setup.webp" alt="添加服务器" width="180"> | <img src="assets/demo/host-install.webp" alt="安装 PI-adaptor" width="180"> | <img src="assets/demo/settings.webp" alt="设置" width="180"> |

### 项目与会话交互

| 项目列表 | 项目详情 | Markdown 回复 | 工具调用展开 |
|---|---|---|---|
| <img src="assets/demo/projects.webp" alt="项目列表" width="180"> | <img src="assets/demo/project-detail.webp" alt="项目详情" width="180"> | <img src="assets/demo/markdown-reply.webp" alt="Markdown 回复" width="180"> | <img src="assets/demo/tools-expanded.webp" alt="工具调用展开" width="180"> |

### 审批、模型与 Skill

| 审批工具调用 | 全局 Skill | 模型服务 | 模型服务详情 |
|---|---|---|---|
| <img src="assets/demo/tool-approval.webp" alt="审批工具调用" width="180"> | <img src="assets/demo/skills.webp" alt="全局 Skill" width="180"> | <img src="assets/demo/model-services.webp" alt="模型服务" width="180"> | <img src="assets/demo/model-provider-detail.webp" alt="模型服务详情" width="180"> |

---

## 鸣谢

- <https://github.com/vastsa/PI-Desktop>
- <https://github.com/pibotspace/PiBot>
