# Unquarantine

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B%20(Apple%20Silicon%20%26%20Intel)-blue)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-AppKit%20Native-orange)](#how-it-works)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

English | [简体中文](README_CN.md)

**Unquarantine** is a lightweight, zero-dependency native macOS menu bar utility that detects in real time when macOS Gatekeeper blocks an unnotarized or unsigned app (*"Apple could not verify ... is free of malware"* / *"is damaged and can't be opened"*), and immediately pops up a floating confirmation dialog to run:

```bash
xattr -r -d com.apple.quarantine '/Applications/YourApp.app'
```

and launch the app in one click.

---

## Demo

https://github.com/user-attachments/assets/798fe2ce-472c-4696-a6f1-750081bae28a

---

## Features

- **Real-time Gatekeeper Detection (Zero Polling, No Accessibility / FDA Needed)**  
  Uses macOS Unified Logging (`/usr/bin/log stream --style ndjson`) to correlate `runningboardd` (`Checking PreventLaunch`) and `syspolicyd` (`Prompt shown`) events in milliseconds.
- **Zero False Positives**  
  Verifies via `getxattr` that `com.apple.quarantine` is actually present and confirms Gatekeeper rejection via `spctl --assess`, so normal notarized first-launch prompts are never interrupted.
- **Seamless System Alert Handoff**  
  On macOS Sequoia, `syspolicyd` holds an evaluation lock on a blocked app while Apple's Gatekeeper alert is still open. If you click **"解除隔离并打开" (Unquarantine & Open)** before dismissing Apple's dialog, Unquarantine removes the quarantine attribute immediately, slides aside out of the way, listens for `syspolicyd` releasing the lock when you click **"Done"**, and automatically launches the app right after.
- **Drag-to-Authorize Onboarding for App Management**  
  Automatically checks macOS **App Management** (`kTCCServiceSystemPolicyAppBundles`) permission at launch. If not granted yet, shows a floating helper window with a draggable `Unquarantine.app` card so you can drop it straight into **System Settings → Privacy & Security → App Management**.
- **Edge-case Safety**
  - Detects read-only `.dmg` volumes (`/Volumes/...`) and reminds you to drag the app to `/Applications` first.
  - Offers one-click Administrator privilege fallback (`osascript` Touch ID / password) for root-owned apps.
  - Displays a prominent red warning and disables the default confirm key if `spctl` reports malware or a revoked certificate.
- **Menu Bar Toolbox**
  - Pause / resume live monitoring
  - Scan `/Applications` and `~/Applications` for unapproved quarantined apps
  - Manually pick or drag-and-drop any `.app` bundle
  - Recent activity log & one-click **Launch at Login** (`LaunchAgent`)

---

## Requirements

- macOS 13.0 (Ventura) or later (tested on macOS 15 Sequoia)
- Apple Silicon (`arm64`) & Intel (`x86_64`) Universal Binary
- **App Management** permission in *System Settings → Privacy & Security → App Management* (guided automatically on first launch)

---

## Installation

### Option 1: Homebrew (Recommended)

```bash
brew install --cask tobemaster56/tap/unquarantine
```

> The Cask automatically removes `com.apple.quarantine` from `Unquarantine.app` after installation. Just open **Unquarantine** from `/Applications` and follow the floating guide to grant **App Management** permission.

To upgrade later:

```bash
brew upgrade --cask tobemaster56/tap/unquarantine
```

### Option 2: Download Prebuilt Release

1. Download `Unquarantine-universal.zip` from [GitHub Releases](https://github.com/tobemaster56/unquarantine/releases).
2. Unzip and move `Unquarantine.app` to `/Applications`.
3. Because this open-source build is ad-hoc signed, remove quarantine on `Unquarantine.app` once before opening it:
   ```bash
   xattr -r -d com.apple.quarantine /Applications/Unquarantine.app
   open /Applications/Unquarantine.app
   ```
4. Follow the floating onboarding window to drag `Unquarantine.app` into **System Settings → Privacy & Security → App Management**.

### Option 3: Build & Install from Source

Requires Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/tobemaster56/unquarantine.git
cd unquarantine

# Build native binary (or pass --universal for arm64 + x86_64)
./build.sh

# Run test suite
./test.sh

# Install to /Applications and launch
./install.sh
```

---

## How It Works

```text
User opens unnotarized App
  │
  ├─► runningboardd logs: Checking PreventLaunch: ... exPath:/Applications/Foo.app/Contents/MacOS/Foo
  ├─► syspolicyd logs:    Prompt shown (6, 0), waiting for response: PST: (path: <hash>), ...
  │
  ▼
Unquarantine correlates path + verifies xattr & spctl
  │
  ├─► Pops up floating confirmation panel with command preview
  ├─► Runs: xattr -r -d com.apple.quarantine '/Applications/Foo.app'
  └─► If Gatekeeper alert is still open, waits for syspolicyd lock release
      ("Adding Gatekeeper denial breadcrumb" / "Code evaluation completed")
      and automatically launches Foo.app
```

---

## Security & Privacy Notice

- Unquarantine runs **100% locally** with zero network requests and zero telemetry.
- It never bypasses Gatekeeper automatically in the background — every `xattr` removal requires your explicit confirmation and shows the exact shell command beforehand.
- Only unquarantine apps from developers and sources you trust.

---

## Uninstall

If installed via Homebrew:

```bash
brew uninstall --cask unquarantine
# Or also remove LaunchAgent and log files:
brew uninstall --cask --zap unquarantine
```

If installed from source or manual download:

```bash
./uninstall.sh
```

Or quit Unquarantine from the menu bar, disable **Launch at Login**, and delete `/Applications/Unquarantine.app`.

---

## License

[MIT](LICENSE)
