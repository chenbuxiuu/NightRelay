# NightRelay

[English](#english) · [简体中文](#简体中文)

## English

NightRelay is a macOS menu bar app for **Codex, Antigravity Desktop, and Antigravity CLI**. If a usage limit interrupts a task, NightRelay checks the quota during the monitoring period. Once the task is eligible, it sends a single request to continue in the original chat.

![NightRelay shows remaining quota and reset times beside two sample tasks](docs/screenshots/Dashboard-English.png)

### Build and open

Use an Apple silicon Mac running macOS 14 or later, with Xcode and the macOS SDK installed. Run these commands from the project root.

```sh
./scripts/test.sh
./scripts/build.sh
open dist/NightRelay.app
```

The build uses the system Swift compiler and signs the app locally. If the app in `dist/` is running, use `./scripts/build.sh --stage` to build a separate copy. The script prints its path.

The interface defaults to Simplified Chinese. Press **⌘,** and select **语言 → English → Save** to switch languages.

### Connect a service

| Service | Setup |
| --- | --- |
| Codex | Keep the desktop app open and signed in to the original account. **Codex Desktop** is the default. Select **NightRelay** in settings for background execution. |
| Antigravity Desktop | Click **Connect**, install the local connector and enable **NightRelay** in Antigravity’s Automations. Keep the desktop app running. |
| Antigravity CLI | Install and sign in to [`agy`](https://antigravity.google/docs/getting-started/?tab=cli). NightRelay also uses it to check quota for both Antigravity clients. |

NightRelay checks `~/.local/bin`, `/opt/homebrew/bin`, and `/usr/local/bin` for `agy`, then looks inside the app. To bundle a local copy, put the executable for your Mac in `.tools/agy` before building. The build verifies its Google signature.

### Add a provider

Implement `UsageProvider` for quota cards, `ResumeProvider` for task recovery, or both. Register each implementation in [ProviderRegistry.builtIn](Sources/Core/Providers.swift) and rebuild. Before enabling a new recovery source with an older Antigravity connector, click its status, select **Update connector**, then turn NightRelay off and back on in Automations.

### Monitor a task

1. If the task has **already stopped**, use **Select Task**. Use **Start Monitoring** to watch for new interruptions and set a deadline and daily limit.
2. Check **Updated** under the service name for the last successful quota check. Each ring shows **remaining** quota and its own reset time. A single reported window gets one centered ring. Dates use month/day and local 24-hour time. **Update pending** means the reset time has passed and a fresh reading is still due.
3. You can close the window. Keep NightRelay running and your Mac awake. Check **Activity Log** for delivery and the original chat for the result.

NightRelay skips completed turns, manual stops, and turns superseded by new input. An uncertain delivery stops automatic retries. Resumed work uses your account’s quota. NightRelay neither buys credits nor grants permissions. Settings, receipts, and monitoring history are stored locally in `~/Library/Application Support/NightRelay/watch.json`.

## 简体中文

NightRelay 是一款 macOS 菜单栏应用，支持 **Codex、Antigravity 桌面版和 Antigravity CLI**。任务因额度用尽而中断后，NightRelay 会在守候期内复查额度。满足续跑条件时，它会向原会话发送一次继续指令。

![NightRelay 中文界面，左侧显示剩余额度和重置时间，右侧为两项示例任务](docs/screenshots/示例.png)

### 构建与启动

使用运行 macOS 14 或更高版本的 Apple 芯片 Mac，并安装带 macOS SDK 的 Xcode。在项目根目录执行以下命令。

```sh
./scripts/test.sh
./scripts/build.sh
open dist/NightRelay.app
```

脚本会调用系统 Swift 编译器，为应用进行本地签名。如果 `dist/` 中的应用正在运行，可用 `./scripts/build.sh --stage` 构建独立副本。脚本会打印新路径。

界面默认使用简体中文。按 **⌘,** 打开设置，在「语言」中选择简体中文或 English，保存即可切换。

### 连接服务

| 服务 | 准备工作 |
| --- | --- |
| Codex | 保持桌面版打开并登录原账号。默认使用「原 App 内续跑」，也可以在设置中选择「后台托管」。 |
| Antigravity 桌面版 | 点「连接桌面版」，安装本地组件，在 Antigravity 的 Automations 中启用 **NightRelay**，保持桌面版运行。 |
| Antigravity CLI | 安装并登录 [`agy`](https://antigravity.google/docs/getting-started/?tab=cli)。NightRelay 也通过它查询两个 Antigravity 客户端共用的额度。 |

NightRelay 会依次在 `~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin` 和应用包中查找 `agy`。如需将其打包，可在构建前把适合本机架构的可执行文件放入 `.tools/agy`。构建脚本会校验其 Google 签名。

### 扩展渠道

查询用量实现 `UsageProvider`，自动续跑实现 `ResumeProvider`，也可以同时接入两项功能。把实现加入 [ProviderRegistry.builtIn](Sources/Core/Providers.swift) 后重新构建。若已安装旧版 Antigravity 连接组件，首次启用新续跑来源前，点击连接状态并选择「更新组件」，再到自动化中关闭并重新启用 NightRelay。详见[渠道接入示例](docs/PROVIDERS.md)。

### 守候任务

1. **已经中断的任务**用「指定任务」加入。要自动捕捉之后发生的中断，点击「开启守候」，选择来源、时长和每日次数。
2. 服务名下的「上次刷新」表示最近一次成功读取额度的时间。每个圆环显示**剩余额度**和对应周期的重置时间。只有一个周期时，单环居中。时间采用本地 24 小时制，跨日显示月和日。「待更新」表示重置时刻已过，正在等待新数据。
3. 可以关闭窗口，保持 NightRelay 运行和 Mac 唤醒。到「守候记录」核对发送情况，回到原会话确认最终结果。

已经完成、手动停止或有新输入的轮次会被跳过。回执不明时，NightRelay 会停止自动重发。续跑消耗原账号额度，应用不会购买额度或自动批准权限。设置、回执和守候记录保存在本机的 `~/Library/Application Support/NightRelay/watch.json`。

## Development · 开发

| Path · 路径 | Purpose · 用途 |
| --- | --- |
| [Sources/App](Sources/App/) | Menu bar, dashboard, quota cards and settings · 菜单栏、主窗口、额度卡片与设置 |
| [Sources/Core](Sources/Core/) | Session discovery, quotas, scheduling and storage · 会话扫描、额度判断、调度与存储 |
| [Sources/Bridge](Sources/Bridge/) | Antigravity desktop connector · 桌面版连接助手 |
| [Resources](Resources/) | Bundle metadata and languages · 应用清单与内置语言包 |
| [Tests](Tests/) · [scripts](scripts/) | Offline fixtures, rendering and build scripts · 离线用例、界面渲染与构建脚本 |

`./scripts/test.sh` runs offline checks with temporary databases and simulated clients. `./scripts/render-test.sh` generates sample screenshots in `.build/` and checks both languages. The icon checks use assets from the installed ChatGPT and Antigravity apps.

`./scripts/test.sh` 在临时目录使用模拟客户端和数据库验证续跑行为。`./scripts/render-test.sh` 检查中英文界面，并将示例截图写入 `.build/`。图标检查需要本机安装的 ChatGPT 和 Antigravity 的资源。

[User guide · 使用指南](docs/USAGE.md) · [Languages · 语言与翻译](docs/LANGUAGES.md) · [Contributor guide · 开发约定](AGENTS.md)

### Interfaces · 接口参考

[OpenAI Codex App Server](https://developers.openai.com/codex/app-server/) · [Antigravity usage](https://antigravity.google/docs/cli/commands/usage/) · [Headless CLI](https://antigravity.google/docs/cli/headless/) · [Sidecars](https://antigravity.google/docs/sidecars/)

Client updates may change local session indexes or experimental desktop queues. 客户端更新可能改变本地会话索引或实验性的桌面队列接口。
