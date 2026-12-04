# NeonBar

原生 macOS Touch Bar + 菜单栏多 Provider AI 用量监控工具（元素氖 `10 Ne` 粉紫霓光视觉风格，纯 Swift + AppKit，零第三方依赖）。

## 核心特性

- **粉紫霓光视觉与元素氖图标**：内置 `10 Ne` 粉紫霓虹琉璃矢量图标（`AppIcon.icns` + 弹窗品牌头），搭配深紫毛玻璃无边框浮动面板、渐变霓光进度条与简洁无副标题的模型组卡片。
- **Touch Bar & 菜单栏双端联动**：Touch Bar Control Strip 右侧常驻 `55.5 × 30.0 pt` 双行紧凑胶囊 + 展开详情条（含系统唤醒 / 屏幕解锁 / ControlStrip 重启自动重注册加固），顶部菜单栏实时显示当前首位分组图标与剩余用量。
- **可扩展多 Provider 分组架构**：基于 `UsageProvider` 协议与 `ProviderRegistry` 注册中心，每个 Provider 独立管理取数逻辑、CLI 版本/更新检测、专属弹窗内容区及摘要渲染；支持原生横向拖拽排序并持久化，**Touch Bar 与菜单栏始终由排在第 1 位的分组驱动**。当前默认启用 `Antigravity` 分组。
- **远端只读检查更新 + 手动立即更新**：通过只读查询 `agy` 官方远端版本清单（SemVer 对比，支持环境变量代理）判断是否有新版本，检查阶段绝不自动下载或安装；确认有新版后展示高亮「立即更新」按钮，点击后才手动执行 `agy update`。
- **无污染取数 & 休眠暂停**：优先调用 `~/bin/agy -p "/usage" --output-format json`（自动清理仅含 `/usage` 的临时 `~/.gemini/antigravity-cli/brain/` 目录），内置 PTY 兜底、20s 进程组超时回收与锁屏/休眠自动暂停。

## 目录结构

```text
neon-bar/
├── Sources/
│   ├── Core/               # 日志、偏好/迁移、LaunchAgent、模型与主题
│   ├── Providers/          # UsageProvider 协议、ProviderRegistry 与 Antigravity 实现
│   └── UI/                 # IconStore、NeonSwitch、ProviderGroupBar、FloatingMenuPanel、Popover、MenuBar、TouchBar
├── Assets/                 # neonbar_icon.svg / neonbar_icon_128.png / Antigravity 图标 & SVG
├── Scripts/
│   ├── generate_icon.swift # 生成 10 Ne AppIcon.icns / 128px 图标 / 256px 预览图
│   ├── build.sh            # 编译、ad-hoc 签名并安装至 /Applications/NeonBar.app
│   └── launch.sh           # 干净环境（env -i）启动 NeonBar.app
└── Tests/
    └── NeonBarTests.swift  # 解析、清理、远端更新状态机、ProviderRegistry 排序与 UI 回归测试
```

## 构建与测试

环境要求：macOS 13.0+、Xcode Command Line Tools（系统自带 `swiftc`）、已安装 Antigravity CLI（`~/bin/agy`）。

```bash
# 运行单元测试
mkdir -p build
swiftc -framework AppKit -framework Foundation -framework QuartzCore \
  Sources/Core/UsageModels.swift \
  Sources/Core/Theme.swift \
  Sources/Core/Logger.swift \
  Sources/UI/IconStore.swift \
  Sources/UI/GradientProgressBar.swift \
  Sources/UI/ProviderGroupBar.swift \
  Sources/UI/FloatingMenuPanel.swift \
  Sources/Providers/UsageProvider.swift \
  Sources/Providers/ProviderRegistry.swift \
  Sources/Providers/Antigravity/UsageParser.swift \
  Sources/Providers/Antigravity/BrainCleanup.swift \
  Sources/Providers/Antigravity/UpdateManager.swift \
  Sources/Providers/Antigravity/AgyRunner.swift \
  Sources/Providers/Antigravity/AntigravityContentViewController.swift \
  Sources/Providers/Antigravity/AntigravityProvider.swift \
  Tests/NeonBarTests.swift \
  -o build/NeonBarTests && ./build/NeonBarTests

# 编译、ad-hoc 签名并安装至 /Applications/NeonBar.app
# （如仅打包不覆盖 /Applications，可加 SKIP_INSTALL=1）
bash Scripts/build.sh

# 干净环境启动
bash Scripts/launch.sh
```

## 日志与自启

- 运行日志：`~/Library/Logs/NeonBar.log`
- 开机自启配置：`~/Library/LaunchAgents/com.yuyu.neonbar.plist`
