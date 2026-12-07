# Watchmate for Codex

Watchmate for Codex 是一个本地 Codex 桌面插件和 macOS 菜单栏组件，用来回答三个问题：

1. 我还剩多少 Codex 用量，什么时候重置？OpenAI API 预付余额还有多少？
2. 哪些任务正在执行、已经完成或可能卡住？
3. 现在最值得我处理的异常是什么？

## 首版能力

- 展示 5 小时和 7 天窗口的已用/剩余比例及本地重置时间。
- 记录 OpenAI API 组织的预付余额，显示最近记录时间、金额变化和历史。
- 汇总最近任务标题、工作目录、更新时间和 token 消耗。
- 根据当前轮次是否完成与最后事件时间，推断 `running`、`completed`、`possibly_stuck`、`failed`。
- 读取原生批处理任务状态与错误。
- 自动生成高用量、疑似卡住和失败提醒。
- 隐私优先：不返回提示词、对话正文、工具输出或 `auth.json`。

## 使用方式

安装后新建一个 Codex 任务，输入以下任一提示：

- `查看 Watchmate for Codex 状态总览`
- `我还剩多少 Codex 用量？`
- `查看 OpenAI API 余额记录`
- `哪些任务正在执行或可能卡住？`

插件包含四个只读 MCP 工具：

- `codex_watchmate_dashboard`
- `codex_watchmate_usage`
- `codex_watchmate_api_balance`
- `codex_watchmate_tasks`

## macOS 菜单栏组件

构建：

```bash
zsh macos/build.sh
```

产物位于 `dist/Watchmate for Codex.app`。将它拖入 `/Applications` 后启动，即可使用“登录时启动”。应用每 15 秒刷新一次，并在任务变为完成、失败或疑似卡住时发送系统通知。

菜单栏应用复用插件的本地 Python 数据层。首次启动时 macOS 会询问通知权限。

### 跟踪 OpenAI API 预付余额

1. 在 Watchmate 菜单栏的 **OpenAI API 预付余额** 区块选择 **打开账单页**。
2. 使用浏览器登录 OpenAI Platform，在同一个 API 组织的 Billing overview 查看 Credit balance。
3. 回到 Watchmate 输入美元金额并保存。下次核对时再次录入，即可看到金额变化和记录时间。

余额为手动记录。菜单栏显示近期快照，`codex_watchmate_api_balance` 可读取最近 30 条。记录保存在 `~/Library/Application Support/CodexWatchmate/api-balance/`，只包含金额和记录时间。公开的 [Costs API](https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/costs) 提供费用数据。预付余额可在 [OpenAI 账单页](https://platform.openai.com/settings/organization/billing/overview) 核对。

## 自定义宠物增强

Watchmate for Codex 0.6 在官方 Codex 宠物之上增加无侵入增强层：

- 自动发现 `~/.codex/pets` 中的自定义宠物并显示当前选择。
- 只在唯一识别到官方宠物窗口时拦截右击；不确定时原样放行。
- 对话框会转换 Quartz/AppKit 屏幕坐标并自动避让宠物；上下空间不足时改放左右侧，多显示器与 Retina 缩放同样适用。
- 按住对话框顶部“咩咩 · Codex 对话”拖动区域即可自由移动窗口。
- 右击咩咩显示迷你对话窗口；`Enter` 发送，`Shift+Enter` 或 `Option+Enter` 换行，中文输入法确认候选时不会误发送。
- 使用本机 `codex app-server` 和现有 Codex 登录，流式显示回复并在同一窗口连续追问。
- Markdown 回复使用完整语法树渲染为适合小窗阅读的富文本，包括多级标题、嵌套列表、任务列表、引用、表格、代码块和可点击链接。
- 回复以约 50ms 合帧增量渲染 Markdown，流式过程实时可见，完成时再执行最终格式收敛。
- 数学公式由内置的离线 KaTeX 渲染，支持 `$...$`、`$$...$$`、分式、根号、求和、积分、矩阵和极限。
- 自动展开 Codex 返回的 `markdown/md` 代码围栏，并把 `latex/tex` 围栏转换为公式；普通编程代码块不受影响。
- 迷你对话固定为只读沙箱且不接受审批，不会在后台修改文件或执行高风险操作。
- 迷你线程为临时线程；退出 Watchmate for Codex 后不会作为历史任务保留。
- 支持新建迷你对话和“清空历史”；清空历史会同时释放后台对话上下文，并保留尚未发送的输入草稿。
- 支持打开 Codex 空白对话、常用指令和官方原始宠物菜单重放。
- 无辅助功能权限时完全不拦截右键。
- 暂停或卸载增强层不会修改 Codex 官方应用或宠物资源。

安装和完整验证：

```bash
zsh macos/verify.sh
zsh macos/install.sh
```

相关说明：

- [官方宠物回归基线](docs/pet-companion-baseline.md)
- [隐私说明](docs/privacy.md)
- [故障排查](docs/pet-troubleshooting.md)

## 状态口径

任务线程数据库没有稳定公开的实时运行字段，所以普通任务状态属于本地事件推断：当前轮次在最后一个 `task_complete` 后仍有新事件时视为执行中；连续 5 分钟没有新事件时标为疑似卡住。批处理任务的状态则直接来自 Codex 本地状态库。

## 产品路线

- v0.2：macOS 菜单栏常驻小组件、系统通知和登录启动（已完成）。
- v0.3：用量趋势、任务耗时分布、按项目聚合。
- v0.4：一键打开对应任务、静默时段、通知去重。

`~/.codex` 内部存储格式可能随 Codex 版本变化；插件已按“数据缺失即降级、不修改状态”的原则设计。

## 说明

Watchmate for Codex 是非官方社区项目，与 OpenAI 无隶属或背书关系。Codex 和 OpenAI 是其各自权利人的商标。
