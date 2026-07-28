# 咩咩增强层故障排查

## 右击没有出现输入框

1. 打开菜单栏 Watchmate for Codex。
2. 确认“启用宠物右键增强”已打开。
3. 点击“授予辅助功能权限”，在系统设置中允许 Watchmate for Codex。
4. 如果 Watchmate for Codex 已经在列表中但仍无效，关闭权限后重新打开，并重启 Watchmate for Codex。
5. 确认 Codex 的咩咩宠物当前已唤醒。

无权限或窗口识别不确定时，增强层会故意放行右键，不会影响官方宠物。

## 迷你对话无法回复

1. 确认 Codex Desktop 已登录。
2. 确认 `/Applications/ChatGPT.app/Contents/Resources/codex` 存在。
3. 点击迷你窗口中的“新建对话”后重试。
4. 如果任务需要修改文件、联网或审批，点击“在 Codex 中打开”，转到完整 Codex 界面继续。

迷你对话固定为只读模式，不会处理需要审批的操作。

## 恢复官方行为

关闭“启用宠物右键增强”，或运行：

```bash
zsh macos/uninstall.sh
```

卸载不会删除 `~/.codex/pets`，也不会修改 `/Applications/ChatGPT.app`。
