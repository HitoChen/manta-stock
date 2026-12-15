# MantaStock 2.0 Alpha

在仓库根目录保留 Swift 1.x。此目录是独立的 Tauri 2 桌面客户端，使用单独的应用标识符，不会沿用旧版辅助功能授权。

## 开发

安装 Node.js 24、Rust stable 和目标系统的本地编译工具。macOS 14+ 需要 Xcode 命令行工具，Windows x64 需要 Visual Studio C++ Build Tools、Windows SDK 和 WebView2。首次构建会从 GitHub 下载 CZSC 及其 Polars 依赖。若刚安装 rustup，macOS 终端先执行 `source "$HOME/.cargo/env"`。

在 desktop 目录运行

```sh
npm ci
npm run tauri dev
```

手动选股可输入 600519、sz000001、bj920001 或 HK01357，回车后暂停跟随。K 线按上海时区显示，日周月线每 60 秒刷新，分钟线每 15 秒刷新。行情来自腾讯，港股分钟线来自东方财富。刷新失败时保留同一股票和周期的上次结果。价格旁的日期对应末根 K 线，底部时间为本地刷新时间。

- macOS 勾选跟随后，在系统设置的隐私与安全性中授予辅助功能权限。通过 Swift 静态桥接共享 [Selection.swift](../Sources/Selection.swift)，无需录屏。
- Windows 仅在同花顺为前台应用时，尝试从 UI Automation 焦点控件名称和窗口标题提取代码。自绘控件可能无法读取，请在实机核对切股结果。识别失败时可手动选股。
- [czsc-core](https://github.com/waditu/czsc/tree/d650a1f/crates/czsc-core) 使用 Apache-2.0 协议，固定到 d650a1f。标准笔最短长度参数为 5，未完成的末笔用虚线表示。中枢沿用 Swift 的三笔重叠与延伸规则，包含末笔的中枢可能变化。上游与 Swift 自定义规则尚未完成全量比对。
- 图表使用 [KLineChart](https://github.com/klinecharts/KLineChart) 内置成交量、MACD。严格笔、六类买卖点、盘中预警及旧版完整行情卡尚未迁移。

## 验证与本地打包

```sh
npm run build
cargo test --locked --manifest-path src-tauri/Cargo.toml --lib
# 需要联网，四条行情路径
cargo test --locked --manifest-path src-tauri/Cargo.toml --lib live -- --ignored --nocapture
# macOS
npm run tauri build -- --debug --bundles app
# Windows
npm run tauri build -- --debug --bundles nsis
```

产物位于 `src-tauri/target/debug/bundle`。这些是内部调试包，未配置正式签名或公证。GitHub Actions 在推送 v2 后分别执行两个平台的构建，Windows 安装包可从对应工作流下载。
