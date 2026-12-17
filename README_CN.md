# Unquarantine

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B%20(Apple%20Silicon%20%26%20Intel)-blue)](#环境要求)
[![Swift](https://img.shields.io/badge/Swift-AppKit%20Native-orange)](#工作原理)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

[English](README.md) | 简体中文

**Unquarantine** 是一个纯 Swift / AppKit 编写的原生 macOS 菜单栏小工具（零外部依赖）。当你打开未公证 / 未签名的第三方 Mac 应用并被系统 Gatekeeper 拦截（“Apple 无法验证……是否包含恶意软件” / “已损坏，无法打开”）时，它会自动弹出悬浮确认窗口，一键执行：

```bash
xattr -r -d com.apple.quarantine '/Applications/YourApp.app'
```

解除隔离属性并自动打开应用。

---

## 演示视频


https://github.com/user-attachments/assets/798fe2ce-472c-4696-a6f1-750081bae28a


---

## 核心特性

- **实时监听，零轮询、零辅助功能权限**  
  通过 macOS 统一日志流（`/usr/bin/log stream --style ndjson`）毫秒级关联 `runningboardd`（`Checking PreventLaunch`）与 `syspolicyd`（`Prompt shown`）事件，无需辅助功能权限，无需完全磁盘访问权限。
- **零误报校验**  
  检测到拦截后，通过 `getxattr` 确认目标应用带有 `com.apple.quarantine` 属性，并通过 `spctl --assess` 复核确实被 Gatekeeper 拒绝，不会打扰已公证应用的正常首次打开提示。
- **自动衔接系统拦截提示框**  
  在 macOS Sequoia 上，只要系统原生弹窗还没点「完成」，`syspolicyd` 就会持有该应用的评估锁。如果你先点了「解除隔离并打开」，工具会先移除隔离属性并自动滑到屏幕顶部避让；等你点击系统提示框的「完成」释放锁后，会自动拉起目标应用。
- **启动即检测 + 悬浮拖拽快捷授权**  
  启动时自动检测 macOS **「App 管理」**（`kTCCServiceSystemPolicyAppBundles`）权限；若未授权，会弹出悬浮引导窗，点击打开系统设置后窗口自动左侧避让，直接按住虚线框内的 `Unquarantine.app` 图标拖入右侧「App 管理」列表即可完成授权。
- **完善的边界与安全处理**
  - 自动识别只读 `.dmg` 卷（`/Volumes/...`），提示先拖入 `/Applications`。
  - 遇到 `root` 属主应用权限不足时，支持一键调用系统管理员权限（Touch ID / 密码）重试。
  - 若 `spctl` 提示恶意软件或证书吊销风险，会醒目警示并取消默认确认键。
- **菜单栏实用功能**
  - 暂停 / 恢复自动监听
  - 一键扫描 `/Applications` 与 `~/Applications` 中未通过公证的隔离应用
  - 手动选择应用或直接拖入 `.app` 图标解除隔离
  - 查看最近处理记录、运行日志与一键开关 **开机自动启动**（`LaunchAgent`）

---

## 环境要求

- macOS 13.0 (Ventura) 及以上（已在 macOS 15 Sequoia 实测）
- 支持 Apple Silicon（`arm64`）与 Intel（`x86_64`）Universal Binary
- 首次运行需授予 **系统设置 → 隐私与安全性 → App 管理** 权限（启动时自动引导）

---

## 安装与使用

### 方式一：Homebrew 安装（推荐）

```bash
brew install --cask tobemaster56/tap/unquarantine
```

> Cask 会在安装后自动为 `Unquarantine.app` 清除隔离属性，装完直接打开应用，按悬浮引导窗拖入 **系统设置 → 隐私与安全性 → App 管理** 即可使用。

后续更新：

```bash
brew upgrade --cask tobemaster56/tap/unquarantine
```

### 方式二：直接下载预编译版本

1. 前往 [GitHub Releases](https://github.com/tobemaster56/unquarantine/releases) 下载 `Unquarantine-universal.zip`。
2. 解压后将 `Unquarantine.app` 拖入 `/Applications`。
3. 由于开源构建为本地 Ad-hoc 签名，首次打开前请先对 `Unquarantine.app` 执行一次解除隔离：
   ```bash
   xattr -r -d com.apple.quarantine /Applications/Unquarantine.app
   open /Applications/Unquarantine.app
   ```
4. 按弹出的引导窗，打开「App 管理」并将虚线框内的 `Unquarantine.app` 图标拖入右侧列表完成授权。

### 方式三：源码构建与安装

需已安装 Xcode Command Line Tools（`xcode-select --install`）：

```bash
git clone https://github.com/tobemaster56/unquarantine.git
cd unquarantine

# 1. 构建（默认当前架构；加 --universal 可构建 arm64 + x86_64 通用包）
./build.sh

# 2. 运行测试套件
./test.sh

# 3. 安装到 /Applications 并启动
./install.sh
```

启动后可在顶部菜单栏看到盾牌图标，点击可勾选 **开机自动启动**。

---

## 工作原理

```text
打开未公证的应用
  │
  ├─► runningboardd 输出：Checking PreventLaunch: ... exPath:/Applications/Foo.app/Contents/MacOS/Foo
  ├─► syspolicyd 输出：   Prompt shown (6, 0), waiting for response: PST: (path: <hash>), ...
  │
  ▼
Unquarantine 关联路径并校验 xattr 与 spctl 状态
  │
  ├─► 弹出原生悬浮确认窗，展示应用图标与完整命令预览
  ├─► 执行：xattr -r -d com.apple.quarantine '/Applications/Foo.app'
  └─► 若系统原生提示框尚未关闭，监听 syspolicyd 释放评估锁
      （Adding Gatekeeper denial breadcrumb / Code evaluation completed）
      待用户点击「完成」后自动拉起应用
```

---

## 隐私与安全说明

- **100% 本地运行**：无任何网络请求、无遥测上报。
- **显式确认**：绝不在后台静默绕过 Gatekeeper，每次执行 `xattr` 前都会清晰展示目标路径和完整命令，由你确认后才执行。
- 请仅对你信任来源的应用解除隔离。

---

## 卸载

如果通过 Homebrew 安装：

```bash
brew uninstall --cask unquarantine
# 如需一并清理开机启动项与日志：
brew uninstall --cask --zap unquarantine
```

如果通过源码或手动安装：

```bash
./uninstall.sh
```

或在菜单栏取消勾选「开机自动启动」并退出后，删除 `/Applications/Unquarantine.app`。

---

## 开源协议

[MIT](LICENSE)
