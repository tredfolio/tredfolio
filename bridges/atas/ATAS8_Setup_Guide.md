# Tredfolio × ATAS 8 / ATAS X Official Read-Only Bridge Guide (v1.0)
# Tredfolio × ATAS 8 / ATAS X 官方开源只读桥接安装指引（免编译直装版）

> **100% Read-Only · Zero Order APIs · Zero Passwords · 100% Local**  
> 本插件严格继承 `ATAS.Indicators.Indicator` 只读观测层，**不含任何下单/改单/撤单/平仓函数**，不联网、不收集账号密码，仅向本机 `%LOCALAPPDATA%\TradingNotes\BridgeInbox\` 写入标准 UTF-8 JSON 文件。

---

## 方法 A：免编译直接安装现成 `.dll`（推荐，普通交易员 30 秒搞定！）

本压缩包已内置官方预编译成品 **`Tredfolio_ATASBridge.dll`**（已在实机 **ATAS X 8.0.16 / .NET 10** 实测通过，**无需安装 .NET SDK 或任何开发工具**）：

1. **导入 `.dll` 插件（二选一）**：
   - **最简方式**：在 ATAS X 任意图表打开 **Indicators（指标）** 窗口 → 点击左下角 **「Add custom indicator（添加自定义指标）」** → 选择本文件夹里的 **`Tredfolio_ATASBridge.dll`**；
   - **手动目录方式**：按 `Win + R` 输入 `%APPDATA%\ATAS X\Indicators` 回车（经典版 ATAS 8 为 `%APPDATA%\ATAS\Indicators`），把 **`Tredfolio_ATASBridge.dll`** 复制进去。
2. **挂到图表并绑定账户（关键一步！）**：
   - 在任意图表打开 **Indicators → Custom**，添加 **`Tredfolio Read-Only Bridge (ATAS 8)`**；
   - **务必打开当前图表顶部的「Chart Trader（图表交易面板）」并在下拉框选中你的交易账户**（否则 ATAS 不会向指标提供账户成交，只会生成占位文件 `orders_atas_ATAS_DEFAULT.json`）。
3. **自动同步完成**：
   - 打开 **Tredfolio 桌面端**，订单、实时买卖报价与图表 K 线将自动进入本地同步池（可点「打开通用同步目录」查看生成的 `orders_atas_<你的账户名>.json`）。

---

## 方法 B：审计源码 & 自编译（适合开发者或旧版 ATAS 6/7）
- 完整 100% 开源 MIT 源码见同目录 **`Tredfolio_ATASBridge.cs`**，你可以逐行检查确认零下单 API；
- 如需针对其他 ATAS 版本自编译，装好 `.NET SDK` 后直接双击 **`Compile_ATAS8_Bridge.cmd`** 即可自动识别 `ATAS X` / `ATAS Platform` 编译安装；
- 如使用 ATAS v6/v7 遇到兼容提示，可把 ATAS 安装目录里的 `ATAS.Indicators.dll` 发邮件至 `support@tredfolio.com`，我们为您免费编译适配版。

---

## 备选方案（自营考核受限账号）
个别 Prop Firm 定制版 ATAS 可能禁用第三方 `.dll` 指标，此时直接在 ATAS 的 **Statistics / Trades** 导出 CSV，进 Tredfolio「**订单同步与合组 → 导入文件**」即可免插件一键入账。
