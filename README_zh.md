# AgyPet — Google Antigravity 原生 macOS 桌面智能伙伴

[English](./README.md) | **简体中文**

基于原生 macOS（Swift + AppKit）开发的轻量级桌面伙伴，灵感来自 Codex 桌面宠物。它通过挂载 Antigravity 全局生命周期 Hooks（`~/.gemini/config/hooks.json`），在桌面上实时展示多对话状态气泡、完成提醒与气泡内单次授权。

## 功能特性
- **原生透明浮窗**：无标题栏、不抢窗口焦点、透明空白区域点击穿透、跨桌面空间常驻；支持**按需动态调整窗口高度**（无气泡时紧贴宠物身高，有气泡时以脚底为锚点精准向上撑开）。
- **兼容 Codex 宠物精灵图**：自动扫描并加载 `~/.codex/pets/*` 下的 `pet.json` 与 `spritesheet.webp`（8×9 像素图网格，自动识别每行有效帧，最近邻缩放保持像素锐利）。
- **多对话分栏堆叠气泡**：
  - 支持同时追踪多个并行对话，每个对话分配独立配色条。
  - 通过 Antigravity 本地 `ConversationService/GetConversation` 自动获取并显示真实对话名称。
  - 思考/执行期间气泡常驻并实时计时；识别后台任务（`fullyIdle: false`），后台跑测试期间不会误报完成。
  - 支持会话持久化（`/tmp/agy-pet-events/.sessions.json`），重启不丢活跃卡片。
- **气泡内单次授权与提醒**：
  - 基于同步 `PreToolUse` Hook，支持在气泡内直接点击 **「✓ 本次同意」** 或 **「✕ 拒绝」**（仅对本次请求生效；若 `AgyPet` 未运行或手动关闭卡片，自动返回 `force_ask` 退回 Antigravity 原生界面确认）。
  - 点击气泡卡片可一键拉起并切回 `Antigravity.app`。
- **极简菜单栏控制**：顶部菜单栏常驻白色极简狐狸模板图标，支持显示/隐藏、清空所有气泡、开关自由走动、开关提示音、开关气泡内单次授权、切换尺寸（小 / 中 / 大 / 特大）与切换宠物模型。

## 环境要求
- macOS 13+，已安装 Xcode Command Line Tools（`swiftc`）
- Google Antigravity 桌面客户端
- `~/.codex/pets/<模型名>/` 目录下至少包含一个宠物模型（含 `pet.json` 与 `spritesheet.webp`，例如 `~/.codex/pets/miyabi-2/`）

## 快速开始
```bash
git clone https://github.com/z007-jj/agy-pet.git
cd agy-pet

# 1. 编译 AgyPet.app 与 agy-pet-hook
./build.sh

# 2. 注册 Antigravity 全局 Hooks（~/.gemini/config/hooks.json）
python3 ./install_hooks.py

# 3. 启动并配置 macOS 登录自启（LaunchAgent）
./install_autostart.sh
```

如果不想配置开机自启，仅手动启动一次：
```bash
open ./dist/AgyPet.app
```

> **提示（实现气泡内「一步授权」）**：如果想避免 Antigravity 原生弹窗二次确认，可在 Antigravity 的 **Settings → Agent Settings & Permissions** 中将 **Non-Workspace File Access** 设为 `allow`、**Tool Execution Policy** 设为 `always-proceed`，由 AgyPet 气泡统一进行单次授权（`AgyPet` 退出时会自动通过 `force_ask` 兜底退回原生弹窗）。

## 手动发送测试通知
```bash
./dist/agy-pet-hook --notify "构建完成啦！"
```

## 取消开机自启
```bash
launchctl bootout gui/$(id -u)/com.agy.pet && rm ~/Library/LaunchAgents/com.agy.pet.plist
```

## 开源协议
[MIT](./LICENSE)
