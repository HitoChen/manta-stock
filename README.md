# MantaStock · 同花顺 Mac 缠论独立悬浮窗

面向 macOS 14+（Universal 双架构，原生支持 Apple Silicon 与 Intel）的轻量缠论 K 线悬浮窗应用。仅通过 macOS **辅助功能**自动跟随 **同花顺 Mac**（兼容标准版与 Pro 版，支持个股页与自选股列表点选），**无需截屏与屏幕录制权限**。

## 核心特性

- **自动跟随同花顺切股**：支持沪深 A 股（`sh`/`sz`）、北交所（`bj`）与港股（`hk`），自动显示股票简称与代码；兼容 `cn.com.10jqka.macstock`（标准版）与 `cn.com.10jqka.macstockPro`（Pro 版）。
- **CZSC 风格核心算法**（[Sources/Core.swift](Sources/Core.swift)）：
  - 方向性 K 线包含合并、顶底分型（同类分型保留极值）、原始 K 线追踪、成笔及破坏后笔延伸重算；
  - 支持 **标准笔** 与 **严格笔** 一键切换；
  - 自动绘制笔级别中枢（`ZG`/`ZD` 标价及右侧虚线延伸）与六类买卖点（`一买/二买/三买`、`一卖/二卖/三卖`，结合 MACD 柱面积与幅度背驰）。
- **多周期区间套与盘中预警**：
  - 一键切换 **5分 / 30分 / 60分 / 日K / 周K / 月K**；
  - 顶部实时预警条监控当前价格与最后一笔（虚线），提示 `潜在三买/三卖`、`潜在一买/一卖`、`潜在二买/二卖` 与中枢关键位。
- **流畅桌面体验**：
  - 支持滚轮缩放、鼠标拖拽平移、双击复位、悬停十字光标与 OHLC 浮条；
  - 支持 **始终置顶 / 允许被其他窗口覆盖** 切换并记住偏好；窗口右上角内置 `⋯` 菜单，不惧刘海屏遮挡状态栏。

## 缠论规则与「严格笔」说明

- **标准笔（默认）**：K 线包含合并后，顶分型与底分型之间至少间隔 **5 根合并 K 线**即可成笔，反应更灵敏，适合短线与 5分/30分 小级别观察。
- **严格笔（勾选「严格笔」）**：在标准笔基础上额外要求：
  1. 顶、底分型之间至少包含 **7 根原始 K 线**；
  2. 顶分型与底分型的价格区间严格不重叠，过滤窄幅横盘毛刺。
- **关于滞后性**：
  - 图上已确认的笔和 `一买/二买/三买`、`一卖/二卖/三卖` 均需等待右侧分型成立，因此天然存在确认滞后；**最后一笔以虚线表示**，在反向笔确认前仍可能延伸变动。
  - 实战可结合 **中枢 `ZG`/`ZD` 右侧延伸关键位**、**顶部盘中潜在预警条** 以及切换 **5分 / 30分** 做区间套，提前观察当下拐点。

## 数据源与刷新策略

所有行情请求封装在 [Sources/Feed.swift](Sources/Feed.swift) 中，均为免 API Key 的公开 HTTP 接口：

| 市场 | 周期 | 数据源 | 接口地址 | 缓存 TTL |
| --- | --- | --- | --- | --- |
| **A 股**（`sh`/`sz`/`bj`） | 日K / 周K / 月K（前复权，640 根） | 腾讯行情 | `web.ifzq.gtimg.cn/appstock/app/fqkline/get` | 60 秒 |
| **A 股**（`sh`/`sz`/`bj`） | 5分 / 30分 / 60分（320 根） | 腾讯行情 | `ifzq.gtimg.cn/appstock/app/kline/mkline` | 15 秒 |
| **港股**（`hk`） | 日K / 周K / 月K（前复权，640 根） | 腾讯行情 | `web.ifzq.gtimg.cn/appstock/app/hkfqkline/get` | 60 秒 |
| **港股**（`hk`） | 5分 / 30分 / 60分（前复权，320 根） | 东方财富 | `push2his.eastmoney.com/api/qt/stock/kline/get` | 15 秒 |

> 说明：同花顺 Mac 客户端仅用于通过辅助功能读取当前股票代码，K 线数据不从同花顺进程内抓取；可在窗口右上角 `⋯` 菜单随时点击「刷新当前股票」立即拉取最新数据。

## 权限说明与使用

1. 将 `MantaStock.app` 拖入 `/Applications`（若直接从 DMG 内双击运行，应用会自动弹窗引导一键移入 `/Applications`）。
2. 首次启动未授权时会自动弹出「权限引导」窗口，在 **系统设置 → 隐私与安全性 → 辅助功能** 中勾选 `MantaStock` 即可。
3. **不需要**「录屏与系统录音」权限。

## 项目结构

```text
Sources/
  Core.swift         # CZSC 风格包含/分型/笔、中枢、MACD、六类买卖点与盘中预警
  Feed.swift         # 腾讯行情 & 东方财富多周期行情拉取与解析
  ChartWindow.swift  # 独立悬浮窗、K 线与缠论绘制、十字光标、缩放/拖拽交互
  Onboarding.swift   # 首次启动辅助功能权限引导窗
  main.swift         # 菜单栏入口、同花顺窗口监听、置顶/覆盖偏好与缓存调度
Tests/main.swift     # 核心算法、盘中预警与多市场行情解析单元测试
Resources/           # AppIcon.icns 与 DMG 拖拽引导背景图
build.sh             # 本地快速构建脚本
package.sh           # Universal/arm64/x86_64 正式签名与可视化 DMG 打包脚本
test.sh              # 单元测试运行脚本
```

## 本地开发、签名打包与 Apple 公证

```bash
# 1. 运行单元测试
./test.sh

# 2. 本地快速构建
./build.sh

# 3. 打包正式签名 DMG（自动读取本机钥匙串中的 Developer ID Application 证书）
./package.sh universal   # 同时支持 arm64 + x86_64（推荐）
./package.sh arm64       # 仅 Apple Silicon
./package.sh x86_64      # 仅 Intel

# 4. 可选：提交 Apple 官方公证并装订票据
xcrun notarytool submit dist/MantaStock-1.0.0-universal.dmg \
  --apple-id "<your-apple-id>" \
  --team-id "<your-team-id>" \
  --password "<app-specific-password>" \
  --wait
xcrun stapler staple dist/MantaStock-1.0.0-universal.dmg
xcrun stapler validate dist/MantaStock-1.0.0-universal.dmg
```

> 免责声明：本项目与公开行情数据仅供本地学习与技术研究，不构成任何投资建议。
