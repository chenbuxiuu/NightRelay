# 为 NightRelay 接入新渠道

把适配器写在 `Sources/Core/` 下的 Swift 文件中，在 [ProviderRegistry.builtIn](../Sources/Core/Providers.swift) 的对应数组里注册实例，然后运行 `./scripts/build.sh --stage`。注册顺序就是界面顺序。这个注册表随应用编译，新增渠道需要重新构建。

| 需要的功能 | 实现和注册 | 结果 |
| --- | --- | --- |
| 仅查用量 | 在 `usages` 中加入 `UsageProvider` | 自动生成卡片，参与定时刷新、手动刷新和单卡重试 |
| 使用已有额度续跑 | 在 `resumes` 中加入 `ResumeProvider`，将 `usage` 指向已有的 `Service` | 自动出现在来源设置与任务列表，共用额度缓存和提交间隔 |
| 两项都支持 | 分别注册两个实现，通过 `usage` 关联 | 同时获得用量卡片和续跑功能 |
| 仅续跑 | 注册 `ResumeProvider`，显式声明 `usage = nil`，实现 `readyWithoutUsage` | 按渠道能确认的恢复条件判断，默认继续等待 |

两种协议都遵守 `Sendable`。渠道 ID 可直接使用字符串字面量，同类 ID 不能重复，不能为空或包含空白、`/`。续跑来源的 ID 会写入守候记录，发布后应保持稳定。用量和续跑的 ID 可以同名。注册时会检查引用的用量渠道是否存在。

## 先接一张用量卡片

下面是只用于离线预览的固定数据。正式接入时，用渠道的真实读数替换示例，查询失败时抛错。

```swift
import Foundation

struct ExampleUsage: UsageProvider {
    let id: Service = "example"
    let name = "Example"
    let icon = ProviderIcon(symbol: "cloud")

    func fetchUsage(paths: Paths) async throws -> Quota {
        let window = Window(fraction: 0.42, short: true, name: "usage.current")
        let group = Bucket(id: "main", title: "Example", windows: [window])
        return Quota(checked: Date(), buckets: [group])
    }
}
```

在 `ProviderRegistry.builtIn` 中给 `usages` 追加 `ExampleUsage()` 即可。省略图标时显示名称首字母。两个内置查询适配器见 [Quotas.swift](../Sources/Core/Quotas.swift)。

- `checked` 是实际获取读数的时间。使用缓存时保留原采样时间。每个分组的 `id` 应唯一，`fraction` 表示剩余比例，范围为 0 到 1。服务返回已用百分比时，换算为 `1 - usedPercent / 100`。
- 可用 `reset` 提供恢复时刻。每个分组最多显示两个圆环，判断能否续跑时会检查所有适用周期。需要按模型区分时实现 `applicableBuckets(in:for:)`，默认检查所有分组。
- 账号可核实时填写 `Quota.account` 和 `Session.account`。读取失败、缺少额度、仅显示无限额都不能证明任务可以续跑。

## 接入续跑

参考 [BuiltinResume.swift](../Sources/Core/BuiltinResume.swift) 中的三个适配器。Antigravity 桌面版和 CLI 的 `id` 分别为 `"desktop"` 和 `"cli"`，两者的 `usage` 都是 `.google`。

1. 提供 `id: Host`、`name: String` 和 `usage: Service?`。客户端未安装、未连接等情况可由 `blocker(paths:)` 返回原因。该方法在后台调用，发送前会再次执行。
2. 实现 `sessions(paths:only:)`。传入 `nil` 时枚举会话，指定 ID 时只返回该会话。会话的 `host` 必须与本渠道一致，`uuid` 可为任意非空、不含 `/` 的稳定标识。用 `input` 标识用户输入，`revision` 标识轮次。仅读到明确限额中断时标记 `.quota`。无法读取时抛错，避免把暂时不可读的任务当成已删除。
3. 实现 `resume(_:context:)`。在后台同步执行，完成渠道准备后、实际提交前调用 `try context.beginSubmission()`，它会复核原会话、账号、模型、令牌和截止时间。仅向原会话发送固定的 `continuationPrompt`。拿到回执后调用一次 `context.report(.accepted)`，再进行必要的观察。成功返回 `nil`，观察失败返回相应的 `Message`。
4. 提交前抛错会安排稍后重试。开始提交后若丢失回执，框架会按结果不明处理并阻止重发。只有能证明未送达时才主动报告 `.notSent(...)`。仅续跑渠道还要实现快速、无副作用的 `readyWithoutUsage(_:now:)`，它在调度和提交前都会被检查。

旧设置会保留已选来源，新增来源可在设置中勾选。曾安装旧版 Antigravity 连接组件时，在首次启用新的续跑来源前，点 Antigravity 卡片的连接状态，选择「更新组件」，然后在 Antigravity 自动化中关闭并重新启用「NightRelay」。这样旧组件就不会因为不认识新来源 ID 而拒绝读取守候记录。只添加用量卡片无需更新组件。

## 验证

运行 `./scripts/test.sh` 检查调度和回执，运行 `./scripts/render-test.sh` 检查界面。两个脚本都使用虚构数据。[ProviderTests.swift](../Tests/ProviderTests.swift) 演示了如何注入独立注册表、模拟渠道读取和验证回执防重。
