# NightRelay 开发指南

适用于本项目。用户操作见 [README.md](README.md) 和 [使用指南](docs/USAGE.md)。当前使用 Swift 5 语言模式，以 macOS 14 为最低部署版本，构建脚本直接调用 `xcrun swiftc`。

## 从哪里开始

| 修改内容 | 入口和相关文件 |
| --- | --- |
| 主窗口与额度圆环 | `Sources/App/Dashboard.swift` 管理分栏、筛选和任务操作，`UsageCard.swift` 管理模型组与圆环，`Style.swift` 提供共用样式 |
| 调度与设置 | `Sources/App/Controller.swift` 管理刷新、计时、持久化和派发，`Panels.swift` 包含设置及守候面板 |
| 会话识别与额度 | `Sources/Core/Inventory.swift` 读取索引并识别终止原因，`Quotas.swift` 解析各服务的额度窗口，`Types.swift` 定义会话和固定指令 |
| 守候与恢复 | `Sources/Core/Ledger.swift` 管理守候、回执、时限和去重，`Storage.swift` 定义本机路径、原子写入及单实例锁 |
| 发送与回执 | `Sources/Core/Runner.swift` 分派通道，`Desktop.swift` 处理 Codex 桌面队列，`Child.swift` 封装子进程和 RPC |
| Antigravity 桌面连接 | `Sources/Core/Bridge.swift` 负责本机通信和校验，`Sources/Bridge/Receiver.swift` 实现独立助手 |
| 文案与语言 | `Sources/Core/Localization.swift`、`Resources/Languages/*.json` 和 [语言说明](docs/LANGUAGES.md) |

## 修改时保持的行为

- 自动守候只接收本次守候开始后出现的明确额度中断。检查会话 ID、输入、终止事件、账号、截止时间和额度。已有新输入、正常结束、手动停止或等待确认时，不能沿用旧请求。
- 保持 `reconcile → gate → reserve → commit → execute → finish` 的顺序。发出指令前先将带令牌的 `reserved` 回执写入磁盘，发送前再次核对。区分提交回执和后续执行结果。只有确认未提交的 `notSent` 可进入重试，回执不明和重启时遗留的预留记录按 `uncertain` 处理。
- Codex 默认通过桌面队列向原会话发送 `continuationPrompt`，仅在标识、队列项和内容都匹配时撤回自己的消息。后台托管由用户选择。保持原会话、沙箱和审批设置。
- Antigravity 桌面和 CLI 是不同的 `Host`，共享 `Service.google` 额度。保留桌面助手的令牌校验、重复发送保护和 CLI 的沙箱参数。查询失败时的一次性手动尝试只适用于用户明确选择的 Antigravity 任务。
- 圆环表示剩余额度。一个周期居中，两个周期并排，缺失周期不补零。只有明确标记无限额、没有周期且未受限时才显示「无限额」。余额充足或消费无上限都不足以推断无限额。
- 服务名下的「上次刷新」用 `quotaRefresh` 格式化 `Quota.checked`，每个圆环分别用 `quotaReset` 格式化自己的 `Window.reset`。缺失显示「重置时间未知」，已到期显示「待更新」。调度通过 `Bucket.nextReset` 估算复查时间，发送前仍须核对实际额度。
- 第三方会话索引只读。修改持久化格式时，兼容既有 `watch.json` 和已安装的助手。测试用 `Paths(home:programs:)` 注入临时目录与模拟程序，避免触碰本机任务、令牌、配置和日志。
- 新文案同步更新 `zh-Hans.json` 和 `en.json`，保留相同键和占位符。切换语言不重置守候、不触发发送，也不翻译固定续跑指令。

## 名称和文档

- 应用包、内置语言包中的产品名和新安装的连接组件统一使用 `NightRelay`。保留 `local.nightrelay.mac`、`local.nightrelay.bridge`、应用数据目录和旧记录的读取兼容性。
- 更新使用方式、构建命令或额度显示时，同步维护 README 的 English 和简体中文两个部分。示例图分别来自 `.build/dashboard-en.png` 和 `.build/dashboard.png`。

## 构建与检查

在仓库根目录运行。主应用和助手各有自己的 `main.swift`，共享 `Sources/Core`。渲染测试使用 `Tests/Render.swift` 作为入口。

| 改动 | 验证方法 |
| --- | --- |
| 核心、桥接或文案 | 在 `Tests/Scenarios.swift`、`Integration.swift` 或 `LanguageTests.swift` 补充对应场景，运行 `./scripts/test.sh` |
| 界面与布局 | 运行 `./scripts/render-test.sh`，检查 `.build/` 中的中英文主窗口、深色模式和到期提示。主窗口覆盖 880 × 710 和 790 × 635，另查 `quota-resets-*.png` 和 `quota-restricted-*.png` 中各周期的时间与受限提示 |
| 应用与助手打包 | 运行 `./scripts/build.sh`，生成并校验 `dist/NightRelay.app`。已有应用正在运行时用 `./scripts/build.sh --stage`，保留现有进程 |

`python3 Tests/QueueProtocol.py` 是可选的本机队列测试，依赖 ChatGPT 内置的 Codex CLI，使用隔离目录和虚构记录。`Tests/LiveCheck.swift` 会读取本机真实状态并查询额度，单独用于需要这类数据的联调。

`.build/`、`dist/` 和可选依赖 `.tools/agy` 均为本地产物，不纳入版本控制。文档截图放在 `docs/screenshots/`，使用渲染测试的示例数据，避免带入真实会话信息。
