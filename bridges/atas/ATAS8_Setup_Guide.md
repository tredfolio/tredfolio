# Tredfolio × ATAS 8 Open-Source Read-Only Bridge Guide
# Tredfolio × ATAS 8 官方开源只读桥接安装指引（v1.0）

> **100% Read-Only · Zero Order APIs · Zero Passwords · 100% Local**  
> 本插件严格继承 `ATAS.Indicators.Indicator` 只读观测层，**不含任何下单/改单/撤单/平仓函数**，不联网、不收集账号密码，仅向本机 `%LOCALAPPDATA%\TradingNotes\BridgeInbox\` 写入标准 UTF-8 JSON 文件。

---

## 1. 适用版本 / Supported Versions
- **主要适配**：**ATAS 8**（`8.0.12` / `8.0.14` / `8.0.15` 及后续 8.x 版本，自动兼容 `.NET 8` 与 `.NET 10` 运行时）。
- **如果使用的是 ATAS v6 / v7**：如双击编译时提示接口差异，请把报错截图发给 `support@tredfolio.com`（或发给作者微信），我们当天出对应版本的适配补丁！

---

## 2. 安装步骤（2 分钟完成）/ Quick Install

### 方法 A：一键自动编译并安装（推荐）
1. 确保本机已安装 **ATAS 8** 与免费 [.NET 8 / 10 SDK](https://dotnet.microsoft.com/download)。
2. 解压后，直接双击 **`Compile_ATAS8_Bridge.cmd`**：
   - 脚本会自动定位你电脑上的 `ATAS Platform\ATAS.Indicators.dll`；
   - 自动检测 ATAS 8 的 `.NET` 运行时版本并编译生成 `Tredfolio_ATASBridge.dll`；
   - 自动把 `.dll` 复制到 `%USERPROFILE%\Documents\ATAS\Indicators\` 与 `%APPDATA%\ATAS\Indicators\`。
3. 重启 **ATAS 8**，在任意图表上打开 **Indicators（指标）→ Custom → Tredfolio Read-Only Bridge (ATAS 8)** 添加即可。
4. 打开 **Tredfolio 桌面端**，无需任何额外配置——订单、实时报价和图表 K 线会自动进入本地同步池！

### 方法 B：交给你的 AI 助手手把手引导（零技术门槛）
如果你不熟悉编译步骤，直接把本文件夹里的 **`Tredfolio_ATASBridge.cs`** 和 **`ATAS8_Setup_Guide.md`** 丢给你的 ChatGPT / Claude / DeepSeek / Cursor，让 AI 一步步引导你在本机跑完 `Compile_ATAS8_Bridge.cmd` 即可。

---

## 3. 自营考核（Prop Firm）受限账号备选方案
极少数自营考核定制版 ATAS 账号可能会禁用第三方自定义 `.dll` 指标。如遇到此情况：
- 直接在 ATAS 的 **Statistics / Trades** 面板导出历史成交 **CSV**，在 Tredfolio 内点击「**订单同步与合组 → 导入文件**」即可免插件一键入账！

---

## 4. 同步内容说明 / What Gets Synced Locally
| 本地目录 (`%LOCALAPPDATA%\TradingNotes\BridgeInbox\`) | 协议 | 用途 |
| :--- | :--- | :--- |
| `orders\orders_atas_<Account>.json` | `TradingNotes.OrderBridge.v1` | FIFO 撮合平仓回合、开仓持仓、净盈亏与自动模拟盘识别 (`Sim/Demo/Replay`) |
| `quotes\quotes_atas_<Account>.json` | `TradingNotes.QuoteFeed.v1` | 节流实时报价，驱动 Tredfolio 虚空做单止盈/止损自动判定 |
| `bars\bars_atas_<Symbol>_<TF>.json` | `TradingNotes.LiveBars.v1` | 图表 OHLC K 线缓存，驱动免截图回放与 18ms 历史形态匹配 |

如有任何编译提示或 ATAS v6/v7 适配需求，欢迎随时反馈：`support@tredfolio.com`
