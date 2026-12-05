# QQ 绑定机制借鉴设计（NeroNet 学习笔记 → Shiroko-NapCat）

> 状态：设计稿（学习整理 + 借鉴方案）
> 来源项目：NeroNet（`RinkaSK/NeroNet`，OneBot v11 实现，QQ 自动接缝方案）
> 学习日期：2026-12-05
> 关联工作：Shiroko-NapCat「适配所有 QQ 版本」计划

## 1. 背景：NapCat / Shiroko-NapCat 当前的接缝方案

- NapCat（v4.18.42 起）的 Packet 接缝基于 `napi2native` native addon，JS 端维护
  版本静态表：`packages/napcat-core/external/napi2native.json`、`packet.json`、`appid.json`。
- 表 key 形态：`napi2native.json` 用 `<fullQQVersion>-<arch>`（如 `3.2.36-55173-x64`），
  `packet.json` 同 key，但值为两倍 RVA；`appid.json` 用 `<fullQQVersion>` 或 `<fullQQVersion>-<arch>`。
- 解析版本链路：`QQBasicInfoWrapper.getFullQQVersion()` → `NTQQPacketApi.InitSendPacket(qqVer)`
  → 查表 → `Napi2NativeLoader.initHook(send, recv)` / `PacketClientSession.init(pid, recv, send)`。
- 版本未命中时的现有报错（`InitSendPacket`）：
  `[Core] [Packet] PacketBackend 不支持当前QQ版本架构：...，请参照 ...releases/tag/... 配置正确的QQ版本！`
- 结果：靠手工逐版补表；新 QQ 版本来了就要有人出差去比对 wrapper 二进制，才能继续支持。

## 2. NeroNet 的方案：自动识别 + 缓存 + 结构化反馈（深挖结论）

### 2.1 总启动链路

1. **发现 QQ 进程**：Windows 用 `Get-Process QQ` + wrapper.module 过滤；Linux 通过 `/proc` 扫描
   exe 名 `qq`、maps 含 `wrapper.node`、主进程过滤；支持 `-BotPid` / `-AdminPid`，多个 QQ 时不自动挑选。
2. **prepare binding（启动前）**：spawn native driver（独立可执行文件）→ 以参数
   `[wrapper, --host-image=<host exe>, --runtime-path=<wrapper>, --prepare=<cacheRoot>]` 运行 locator
   （Capstone 反编译引擎）。driver 从 stdout 逐行读 JSON events。
3. **launch QQ**：注入 binding，走 `LD_PRELOAD`（Linux）/ DLL（Windows），binding 文本经
   `NERONET_NATIVE_LAUNCH_FD=3` 通道 + endpoint 传给 QQ 内组件；endpoint 为
   `<home>/run/native-<pid>.sock`。
4. **probe**：连组件 socket，`native-<pid>.sock`，判断 ready / login-wait / refused / unavailable。
5. **attach / 失败恢复**：自动重试、重启 QQ、guard、status。

### 2.2 prepare 状态机（关键事实）

- preparation events（JSON lines）：
  `{"bindingPreparation":true,"schema":1,"state":"%s","imageSha256":"%s","runtimeVerified":false,"engine":"native-host","cacheHit":%s}`
- 合法 states：`discovering` / `structurally-validated` / `known-failure`（`incomplete` 为中间态/失败态之一）。
- 一次 prepare 成功要求：`last.state === "structurally-validated"` 且 `typeof last.binding === "string"`；
  `events` 中所有 discovering 事件的 `imageSha256` 必须一致，且 `cacheHit` 用于命中缓存。
- `imageSha256` = wrapper 程序文件的 sha256；binding 文件必须在 cacheRoot（realpath）之下。

### 2.3 缓存设计

- cacheRoot 候选顺序：`$XDG_CACHE_HOME/NeroNet/binding-cache`、`<home>/binding-cache`、
  `$XDG_RUNTIME_DIR/neronet-binding-cache`、`/tmp/neronet-<uid>/binding-cache`。
- 每层都做属主/权限检查（仅当前用户、mode 0700）；不可用抛 `NERONET_BINDING_CACHE_UNAVAILABLE`。
- 同 imageSha256 命中 → `cacheHit: true`，跳过重新识别。
- 失败 → state `known-failure`：同一 QQ 程序文件识别失败会被记住，后续启动直接报该原因，
  直到重新运行 start；超时/临时错误不记失败。

### 2.4 校验 / 错误码 / 预算

- control ABI：`9`；errorId 正则 `/^NERONET_[A-Z0-9_]{3,120}$/`；stage 正则 `/^[a-z0-9][a-z0-9\-]{0,47}$/`；
  operations：`["start","status","stop"]`；cleanup 状态：`absent`/`not-required`/`drained`/`pending`/`unknown`。
- build 一致性：`NERONET_NATIVE_BUILD_MISMATCH_RESTART_QQ`；组件报告含
  `LOADED_DLL_DIFFERS_FROM_REQUESTED_BUILD` 等。
- start 判定：prepare 完后 spawn QQ，driver 通过控制记录（liveRuntime / lifecycleHealth）判断：
  exit 正常 + runtime phase/code → `ready`；QQ 以退出码 2 进入登录等待（code 210, phase 5 等条件）
  → `login-wait`。
- 错误分类：`not-started` / `build-mismatch` / `rejected` / `unresolved` / `deferred` / `failed`。
- binding rule 失败事件：`bindingRuleFailure`，含 `rule`（如 `NERONET_BINDING_DESCRIPTOR_...`）
  与 `detailCode`（如 `NERONET_BINDING_DESCRIPTOR_INCOMPLETE_SERVICE_ROUTE_GUARD`、
  `..._OUTSIDE_IMAGE`）。
- 预算：`CONTROL_BUDGET_MS=25s`、`DISCOVERY_BUDGET_MS=62s`、`MAX_OUTPUT=256KB`；超时 kill。

### 2.5 失败恢复 / 状态 / 保护 / 诊断设计（可直接借鉴的交互形态）

- 自动重试：prepare/attach 失败后依次 15s、60s、每次加倍，最长 5 分钟自动再试
  （`automaticDelaysMs=[15s,60s]`, `automaticMaxMs=5min`）。
- QQ 重启重试：`RELAUNCH_DELAYS=[2,5,15,30,60]s`；连接恢复（reattach）：`REATTACH_DELAYS=[2,5,15,60,300]s`。
- 状态文本（STATE_TEXTS）：
  - `preparing-binding`：「正在识别当前 QQ。第一次遇到一个 QQ 版本时需要一些时间（通常几秒，最长几分钟），之后会直接使用保存的结果。」
  - `starting`：「正在接入 QQ。」
  - `qq-initializing` / `login-wait` / `waiting-for-bot` / `recovering` / `attached` / `stopped`。
- 状态接口：127.0.0.1:5100/status → JSON：`ready/attached/state/pid/reason/guarded/waitingForLogin/waitingSince/wasReadyBefore`；
  HTML 状态页每 5s 刷新。
- 保护：失败后对 QQ 进程启用 guard（`data/native-startup-unresolved.json`，schema 1），
  QQ 进程退出前不再接入；`RETRY` 文件用于让正在运行的实例在 start 被再次调用时重试。
- 诊断：startup result/report 文件、supervisor-metadata.jsonl、DRIVER_ADVICE、GUARD_REASONS、
  exitAdvice 等。

### 2.6 版本相关事实

- QQ 内部版本形态正则：`/^\d+\.\d+\.\d+-\d+$/`（如 `3.2.36-55173`）。
- Windows 已确认适配版本（`CONFIRMED_QQ_VERSIONS`）：`9.9.25`、`9.9.30`、`9.9.32`、`9.9.37`。
- Linux 实测：QQ `3.2.33` / `3.2.34` / `3.2.35` 上识别 + 接入 + 消息收发；`3.2.36`（测试版）方向一致。
- 「第一次遇到新版本 → 自动识别（通常几秒，最长几分钟）→ 缓存 → 之后直接使用」。

## 3. 对 Shiroko-NapCat 的借鉴要点

| NeroNet 设计 | 对 Shiroko-NapCat 的意义 | 落地难度 |
|---|---|---|
| 原生 locator（Capstone）+ binding descriptor | 根因：QQ 内部函数槽位/对象偏移由原生程序从映像里算出 | 高（需 C++ 原生组件 + 控制通道 + runtime） |
| 自动识别 + 缓存（imageSha256 / cacheHit / known-failure） | 版本未知时自动出表 + 缓存 + 失败记忆 | 中（JS：可按版本缓存 JSON；失败缓存可 JS 实现） |
| 结构化错误（NERONET_BINDING_* / stage / operation / cleanup / ABI） | NapCat 现有报错是裸字符串 | 低（文案 + 类型） |
| 状态机 / retry / status / guard / 诊断 | NapCat shell 已有日志与 WebUI，可映射 | 中 |
| 版本确认列表 + versionHint | NapCat 可加「当前 QQ X 不在已确认适配版本」提示 | 低 |

## 4. 可落地的借鉴方案（分阶段）

### Phase 1（推荐立即启动）：交互层 + 缓存 + 状态 —— 全部在现有 JS 架构内可实现

1. **版本解析健壮化**：`getFullQQVersion()` / `getQQBuildStr()` 复用 NeroNet 的版本正则
   `/^\d+\.\d+\.\d+-\d+$/` 与 `getQUAFallback` 的 QUa 命名规则（`V1_LNX_<version>_<build>_GW_B`）。
2. **未知版本结构化反馈**：把 `InitSendPacket` 的裸错改成带版本号 + 版本提示的错
   （「当前 QQ 是 X，不在已确认适配版本（…）里，这很可能就是原因。可以把 QQ 换成其中一个版本再试。」）。
3. **绑定缓存**：按「QQ 版本 + 架构」把已识别成功的 hook 信息（send/recv + appid/qua）写入
   用户数据目录缓存（如 `<data>/NapCat/binding-cache/<version>-<arch>.json`）；命中直接用。
4. **失败缓存**：识别失败时记 `known-failure`（key: QQ 程序文件指纹），启动直接报上次原因，
   直到重新运行（或清除缓存）。
5. **状态文本 / retry / status / guard**：把 NeroNet 的状态文案、重试延迟、127.0.0.1:5100 风格
   status 接入 NapCat shell/WebUI/日志。

### Phase 2：识别能力增强

- 为「手工表 + 自动识别」提供候选版本机制（binding candidates / 歧义处理），JS 侧可实现
  「同一版本多个候选 offset 组合」的尝试策略。

### Phase 3：原生绑定引擎

- 移植/自研 Capstone 反编译 locator → binding descriptor → 槽位注入；这是「全版本自动适配」
  的最终路径，短期内静态表 + Phase 1/2 会先解决「新版本进来怎么办」的交互问题。

## 5. 结论

- NeroNet 的「自动识别 + 缓存 + 结构化反馈 + 状态管理」是一个完整、可运营的方案；其核心壁垒在
  native locator，但交互层、缓存层、错误层都有大量可直接借鉴的、且在 JS 生态内可落地的设计。
- Shiroko-NapCat「只做 Linux」的当前阶段，Phase 1（低成本、立刻收益）是最合适的第一步；
  之后再逐步把 Phase 2 的候选策略与 Phase 3 的原生识别接上，目标是「适配所有 QQ 版本」。

## 6. 待办

- [ ] Phase 1.1：版本正则 / QUa / appid 解析复用确认。
- [ ] Phase 1.2：未知版本结构化报错 + 版本提示文案落地。
- [ ] Phase 1.3：binding cache 文件 + 失败缓存实现。
- [ ] Phase 1.4：shell 状态文本 / retry / status / guard 接入。
- [ ] Phase 2：候选版本自动切换设计评审。
- [ ] Phase 3：原生 locator 移植评估（C++ 组件 + control ABI + runtime 协议）。
