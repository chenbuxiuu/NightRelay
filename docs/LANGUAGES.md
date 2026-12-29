# 为 NightRelay 添加语言

每种语言对应一个 UTF-8 JSON 文件。内置的[简体中文](../Resources/Languages/zh-Hans.json)和[英文](../Resources/Languages/en.json)都是完整样本。直接复制英文文件可以保留全部键和占位符。

| 使用场景 | 文件放在哪里 | 生效方式 |
| --- | --- | --- |
| 给本机安装的 NightRelay 添加语言 | `~/Library/Application Support/NightRelay/Languages/` | 齿轮 → 语言 → 文件夹。放入文件后切回设置，或点刷新，再选择语言并保存 |
| 给下一次构建增加内置语言 | `Resources/Languages/` | 放入文件后正常构建。构建脚本会自动收录所有 `.json` 文件 |

两种方式都无需修改 Swift 代码或维护语言列表。保留应用包的原有内容和签名，个人语言文件放在本机的语言文件夹里即可。

## 一个最小样例

把以下内容保存为 `fr.json`。设置里的下拉列表会显示 **Français**。这个示例只翻译几个控件，其他文字沿用英文。

```json
{
  "name": "Français",
  "strings": {
    "settings.title": "Réglages",
    "language.title": "Langue",
    "common.save": "Enregistrer",
    "common.cancel": "Annuler",
    "menu.until": "Surveillance jusqu’à {time}"
  }
}
```

## 文件约定

- 文件名使用语言代码，如 `ja.json`、`pt-BR.json` 或 `zh-Hant.json`。代码决定界面的书写方向和常规日期时间格式。每个语言代码只加载一次，内置文件优先。
- 额度卡片始终使用 24 小时制，跨日时在时间前加上月和日。`usage.updated` 表示上次读取时间，`usage.reset` 表示单个圆环对应的重置时间。两项都要保留 `{time}`，译文尽量简短。
- `name` 是下拉列表中显示的语言名称。请使用单行、非空的本地名称。复制 `en.json.example` 后，记得去掉 `.example` 后缀并改用新的语言代码。
- `strings` 中只翻译右侧字符串。保留左侧键名，以及 `{time}`、`{count}`、`{reason}` 等占位符的拼写。可以按语序调整它们的位置。`.one` 和 `.other` 分别用于数量为 1 和其他数量的情况。
- 缺少条目、空白译文或占位符不匹配时，该项回退到英文。无效 JSON、非字符串译文、重复的语言代码、符号链接或超过 1 MiB 的文件会跳过。把指针移到设置中的警告上可以查看跳过的文件名。
- 删除已选的外部文件后，重新载入会临时使用简体中文。补回同名文件可恢复已保存的选择。语言文件不改变任务、权限、额度判断或发给原会话的指令。

## 验证新语言

在设置中点「重新载入语言文件」，选择新语言并检查预览。点「保存」后，主窗口和菜单栏一起切换。检查模型组菜单、各圆环下方的时间和错误提示能否完整显示。

在项目根目录运行 `./scripts/test.sh` 检查内置中英文、外部文件加载、占位符、回退文案和旧日志。`./scripts/render-test.sh` 会渲染中英文界面，并在临时目录中模拟守候期间添加和移除语言文件。

## Testing a new language

Copy [en.json](../Resources/Languages/en.json) to the local languages folder using a new language code. Keep `app.name` as `NightRelay`, translate the other values and preserve the placeholders. Choose **Reload Language Files** in Settings, preview the new language and click **Save**. Check the model menu and each ring’s reset time at the minimum window size.
