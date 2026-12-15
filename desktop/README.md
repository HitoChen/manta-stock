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

## 菜单栏与跟随

macOS 菜单栏使用单色折线图标，Windows 使用系统托盘。关闭窗口会隐藏到后台，可通过菜单显示窗口、刷新行情、切换跟随和置顶，或选择退出。macOS 也可以点 Dock 图标重新显示窗口。

macOS 开启跟随且缺少权限时，每次启动最多主动提示一次。授权后自动重试。若旧测试包的签名导致授权失效，请先退出同一标识符的旧版本，在辅助功能列表移除旧条目后重新授权当前签名版。

## 缠论计算

两端共用 [Rust 分析模块](src-tauri/src/market/chan.rs)，依赖固定到 [waditu/czsc d650a1f](https://github.com/waditu/czsc/tree/d650a1f/crates)（Apache-2.0）。Swift 仅用于 macOS 辅助功能桥接。

- 标准笔调用 `czsc_core::analyze::CZSC`，最短长度为 5。严格笔使用同一引擎逐根更新，仅接受含两侧分型外翼跨度至少 7 根原始 K 线、顶分型低点高于底分型高点的笔。候选笔被拒后退回待成笔序列，并用同一根 K 线复查上一笔是否被破坏。
- 中枢遵循 [CZSC 上游测试](https://github.com/waditu/czsc/blob/d650a1f/tests/unit/test_structure_analysis_api.py#L110-L116)，将 `get_finished_bis()` 返回的已完成笔传给 `get_zs_seq`。未完成的末笔不参与中枢计算。只显示至少三笔、区间有正宽度且通过 `is_valid` 的结果。虚线表示未完成末笔，其信号带问号。历史标记定位到笔端点，实际识别时间更晚，后续行情可能改变结果。图表显示当前笔序列上的信号，历史上出现过又因笔回退而消失的信号不保留。
- “买卖点”显示 [czsc-signals 的 CXT 函数](https://github.com/waditu/czsc/blob/d650a1f/crates/czsc-signals/src/cxt.rs) 输出。一买和一卖采用 V221126，二买和二卖采用 V230320，三买和三卖采用 V230318，除倒数笔序号 di 外使用上游默认参数。与 1.x 的自定义背驰判定可能不同。
- 盘中预警沿用 MantaStock 自定义阈值，结合中枢、末笔、最新价格及 CZSC MACD 计算。提示均未确认，刷新失败时暂停。切换严格笔无需重发网络请求。
- 图表使用 [KLineChart](https://github.com/klinecharts/KLineChart) 内置成交量和 MACD 副图。旧版完整行情卡仍待迁移。

## 验证与本地打包

```sh
npm run build
cargo test --locked --manifest-path src-tauri/Cargo.toml --lib
# 需要联网，四条行情路径
cargo test --locked --manifest-path src-tauri/Cargo.toml --lib live -- --ignored --nocapture
# macOS
./build-mac.sh
# Windows
npm run tauri build -- --debug --bundles nsis
```

macOS 本地调试包输出到 `../dist/MantaStock V2.app`。构建脚本优先使用钥匙串中的 Developer ID Application 签名，可用 `MANTA_SIGN_ID` 指定固定证书。调试包未公证。首次从临时签名切换或更换证书后，旧的辅助功能授权可能失效。开启跟随后，点「打开辅助功能」，移除失效的旧条目，再点「定位当前应用」将本次构建的应用拖入列表并开启。无需录屏权限。Windows 产物位于 `src-tauri/target/debug/bundle`。GitHub Actions 在推送 v2 后分别执行两个平台的构建，Windows 安装包可从对应工作流下载。
