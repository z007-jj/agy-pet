# AgyPet — Google Antigravity 跨平台桌面智能伙伴（macOS & Windows）

[English](README.md)

面向 **Google Antigravity** 的轻量级桌面智能伙伴，同时支持 **macOS**（原生 Swift + AppKit）与 **Windows**（PySide6 + Win32），灵感来自 Codex 桌面宠物。通过挂载 Antigravity 全局生命周期 Hooks（`~/.gemini/config/hooks.json`），在桌面上实时展示多对话状态气泡、完成提醒与气泡内单次授权。

## 功能特性
- **透明悬浮窗**：无标题栏、不抢窗口焦点、空白区域点击穿透、置顶常驻；支持**按需动态调整窗口高度**（无气泡时紧贴宠物身高，有气泡时以脚底为锚点精准向上撑开）。
- **兼容 Codex 宠物精灵图**：自动扫描并加载 `~/.codex/pets/*` 下的 `pet.json` 与 `spritesheet.webp`（8×9 像素图网格，自动识别每行有效帧，最近邻缩放保持像素锐利）。
- **多对话分栏堆叠气泡**：
  - 支持同时追踪多个并行对话，每个对话分配独立配色条。
  - 通过 Antigravity 本地 `ConversationService/GetConversation` 自动获取并显示真实对话名称。
  - 思考/执行期间气泡常驻并实时计时；识别后台任务（`fullyIdle: false`），后台跑测试期间不会误报完成。
  - 支持会话持久化，重启不丢活跃卡片。
- **气泡内单次授权与提醒**：
  - 基于同步 `PreToolUse` Hook，支持在气泡内直接点击 **「✓ 本次同意」** 或 **「✕ 拒绝」**（仅对本次请求生效；若 `AgyPet` 未运行或手动关闭卡片，自动返回 `force_ask` 退回 Antigravity 原生界面确认）。
  - 点击气泡卡片可一键拉起并切回 `Antigravity` 窗口。
- **极简菜单栏 / 系统托盘控制**：macOS 顶部菜单栏与 Windows 右下角系统托盘常驻白色极简狐狸图标，支持显示/隐藏、清空所有气泡、开关自由走动、开关提示音、开关气泡内单次授权、切换尺寸（小 / 中 / 大 / 特大）与切换宠物模型。

## 前置条件
- 已安装 Google Antigravity 桌面客户端
- 宠物模型目录位于 `~/.codex/pets/<模型名>/`（Windows 为 `%USERPROFILE%\.codex\pets\<模型名>\`），包含 `pet.json` 与 `spritesheet.webp`（例如 `miyabi-2`）。

---

## macOS 快速开始
需要 macOS 13+ 与 Xcode Command Line Tools（`swiftc`）。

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

- **仅手动启动一次（不配置自启）**：
  ```bash
  open ./dist/AgyPet.app
  ```
- **手动发送测试通知**：
  ```bash
  ./dist/agy-pet-hook --notify "构建完成啦！"
  ```
- **取消开机自启**：
  ```bash
  launchctl bootout gui/$(id -u)/com.agy.pet && rm ~/Library/LaunchAgents/com.agy.pet.plist
  ```

---

## Windows 快速开始
需要 Windows 10/11 与 Python 3.10+。

```powershell
git clone https://github.com/z007-jj/agy-pet.git
cd agy-pet

# 1. 安装 PySide6 依赖、注册全局 Hooks 并后台启动 AgyPet
.\windows\install.ps1

# 2. （可选）配置 Windows 开机自启
.\windows\install_autostart.ps1
```

- **手动发送测试通知**：
  ```powershell
  python .\windows\agy_pet_hook.py --notify "构建完成啦！"
  ```
- **取消开机自启**：删除 `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\AgyPet.lnk` 即可。

---

> **提示（实现气泡内「一步授权」）**：如果想避免 Antigravity 原生弹窗二次确认，可在 Antigravity 的 **Settings → Agent Settings & Permissions** 中将 **Non-Workspace File Access** 设为 `allow`、**Tool Execution Policy** 设为 `always-proceed`，由 AgyPet 气泡统一进行单次授权（`AgyPet` 退出时会自动通过 `force_ask` 兜底退回原生弹窗）。

## 开源协议
[MIT](./LICENSE)
