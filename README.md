<p align="center">
  <img src="assets/tredfolio_github_banner.png" alt="Tredfolio — Local-First Trading Journal & Cross-AI Permanent Memory" width="100%" />
</p>

<p align="center">
  <a href="https://tredfolio.com"><img src="https://img.shields.io/badge/Official%20Website-tredfolio.com-D8B57C?style=for-the-badge" alt="Official Website" /></a>
  <a href="https://tredfolio.com/download.html"><img src="https://img.shields.io/badge/Latest%20Release-v1.5.8-1E40AF?style=for-the-badge" alt="Latest Release v1.5.8" /></a>
  <a href="https://tredfolio.com/manuals.html"><img src="https://img.shields.io/badge/User%20Guides-15%20Languages%20PDF-059669?style=for-the-badge" alt="15-Language User Guides" /></a>
  <img src="https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011-0F172A?style=for-the-badge" alt="Windows 10/11" />
  <img src="https://img.shields.io/badge/Storage-100%25%20Local%20SQLite-10B981?style=for-the-badge" alt="100% Local SQLite" />
  <img src="https://img.shields.io/badge/Languages-15%20Global%20UI-6366F1?style=for-the-badge" alt="15 Languages" />
</p>

<h3 align="center">
  Local-First Desktop Trading Journal, 18ms Visual K-Line Matcher &amp; Cross-AI Permanent Memory Engine.
</h3>

<p align="center">
  <strong>Zero cloud lock-in · Zero broker password custody · Zero monthly subscriptions · Open-source read-only bridges</strong><br/>
  <a href="https://tredfolio.com/download.html"><strong>⬇ Download Windows App (v1.5.8)</strong></a> &nbsp;·&nbsp;
  <a href="https://tredfolio.com/manuals.html"><strong>📖 User Guides (15 Languages PDF)</strong></a> &nbsp;·&nbsp;
  <a href="bridges/mt4/Tredfolio_OrderBridge.mq4"><strong>🔍 Audit Open-Source MT4 Bridge</strong></a> &nbsp;·&nbsp;
  <a href="docs/AI_SYNC_PROTOCOL.md"><strong>🤖 Cross-AI Sync Protocol (V2)</strong></a> &nbsp;·&nbsp;
  <a href="https://tredfolio.com/enterprise.html"><strong>🏢 Enterprise Edition</strong></a>
</p>

---

## Why Tredfolio?

Most trading journals fail traders for three reasons:
1. **Cloud Subscription Fatigue & Privacy Risk** — Uploading years of edge, entries, and PnL to a $49/month SaaS cloud is expensive and unnecessary.
2. **Human Memory & AI Amnesia** — Under live market pressure, traders repeat the exact same losing setups; meanwhile, every new ChatGPT / Claude / DeepSeek chat window forgets your strategy history and past discipline leaks.
3. **Manual Screenshot Friction** — Taking, cropping, and organizing entry & post-exit charts by hand kills journaling consistency within a week.

**Tredfolio** solves all three as a fast, native Windows 10/11 desktop app (`.NET 10 + SQLite WAL`) whose core ledger stays **100% on your own hard drive** — while keeping its broker sync bridge **100% open-source and read-only** right here on GitHub for full public security audit.

---

## Core Capabilities

| Capability | What It Does |
| :--- | :--- |
| **⚡ Visual Similarity % Radar (`v1.5.8`)** | Scans your live K-lines or manual screenshots against your entire historical review vault — displaying clear **Similarity %**, profit/loss badges, side-by-side chart comparison, and past review notes before you pull the trigger. |
| **🧠 Cross-AI Permanent Memory (`AI_TRADER_MEMORY.md`)** | Acts as a portable local Project Memory cartridge across **ChatGPT, Claude, DeepSeek, Kimi, Doubao, Cursor, and local AI agents**. Open any new AI window and inherit your full strategy evolution (`v1.0 → v1.1`), emotion patterns, and broker facts in 1 second. |
| **🌿 3-Layer Strategy Library + 🤖 AI Strategy Upgrade (`v1.5.8`)** | Clean left strategy list → right version comparison (`v1.0 → v1.1 → v1.2`) with frozen per-version battle stats → double-click to open a standalone details editor featuring **1-click AI Strategy Upgrade** to refine rules with AI and auto-iterate. |
| **📊 Spacious Analytics & Large-Font Inspector (`v1.5.8`)** | Equity curves, R-multiple & habit attribution rankings, plus a redesigned compact order list paired with enlarged K-line previews and a spacious readable review panel. |
| **🔒 Open-Source Read-Only Broker Sync** | Supports MT4/MT5 live bridge, cTrader, TradingView, NinjaTrader, Tradovate, IBKR, Binance, OKX, Bybit, and A-share brokers. **Zero `OrderSend()`, zero trade execution APIs, zero password collection.** |
| **🌍 15 Global Languages + Official PDF Guides (`v1.5.8`)** | Full UI localization & official 12-page A4 PDF User Guides across English, Simplified/Traditional Chinese, Japanese, Korean, German, French, Spanish, Portuguese, Russian, Arabic (RTL), Italian, Turkish, Vietnamese, and Indonesian — see [tredfolio.com/manuals.html](https://tredfolio.com/manuals.html). |

---

## What Is Open-Source in This Repository?

We follow an **Open-Bridge & Open-Protocol** transparency model:

- ✅ **`bridges/mt4/Tredfolio_OrderBridge.mq4`** *(MIT Licensed)* — Complete, auditable MQL4 source code for our read-only order & OHLC bar exporter. You can inspect every line and compile it yourself in MetaEditor. See [`bridges/README.md`](bridges/README.md).
- ✅ **`docs/AI_SYNC_PROTOCOL.md`** *(MIT Licensed)* — Full public specification of `TREDFOLIO_AI_SYNC_V2`, `AI_TRADER_MEMORY.md`, and the `ai_inbox/` local agent drop protocol so developers and AI power users can build custom scripts, MCP connectors, or agent workflows.
- 🔒 **Tredfolio Desktop Application (`Tredfolio.exe`)** *(Proprietary Commercial Software)* — Distributed as an official Windows release binary via [tredfolio.com](https://tredfolio.com/download.html) and [GitHub Releases](../../releases) with published SHA-256 checksums.

---

## Security & Trust Architecture

| Question | Tredfolio Guarantee |
| :--- | :--- |
| Can Tredfolio place, modify, or close trades? | **Never.** The open-source bridge contains zero execution functions (`OrderSend`, `OrderModify`, `OrderClose` do not exist). |
| Do I ever enter my broker password or API secret? | **Never.** Everything syncs strictly via local read-only file export on your own PC. |
| Where are my journal notes and screenshots stored? | **100% locally** in your Windows SQLite database with one-click portable `.zip` backup/restore. |
| Can an AI hallucinate or alter my real PnL? | **Never.** Broker-synced prices, timestamps, ticket IDs, and PnL are read-only locked; mismatches are intercepted in the calibration preview. |

---

## Transparent Pricing (No Subscription Traps)

| Tier | Price | What's Included |
| :--- | :--- | :--- |
| **Core Edition** | **Free Forever** | Unlimited local trade journaling, strategy version tree, open-source read-only broker sync, zero-screenshot auto K-line charts, Cross-AI Permanent Memory, analytics & CSV/HTML export + **5-day full Pro trial** on sign-up. |
| **Lifetime Pro** | **$9.9 One-Time** | Permanent unlock of unlimited **18ms Visual K-Line History Matching** + all future Pro updates. Account-bound (1 active PC at a time; instant transfer to a new PC). |
| **Enterprise / Prop-Firm Cloud Edition** | **10 / 20 / 50 Seats** | Independent Boss Console, multi-seat trader evaluation, remote cloud note sync, seat recycling with permanent candidate archiving, and one-click offline archive export. See [tredfolio.com/enterprise.html](https://tredfolio.com/enterprise.html). |

---

## Quick Start (Windows 10 / 11)

1. Download the latest installer bundle **`Tredfolio_Setup_Bundle_v1.5.8.zip`** from **[tredfolio.com/download.html](https://tredfolio.com/download.html)** (or the [Releases](../../releases) tab — includes the English User Guide PDF; all 15 language PDFs are available at [tredfolio.com/manuals.html](https://tredfolio.com/manuals.html)).
2. *(Optional Security Check)* Verify the file hash in PowerShell:
   ```powershell
   Get-FileHash .\Tredfolio_Setup_Bundle_v1.5.8.zip -Algorithm SHA256
   ```
3. Extract the ZIP and double-click **`Tredfolio.exe`** directly (or **`Install_Tredfolio.cmd`**).
4. *(Optional MT4/MT5 Sync)* Inside Tredfolio, click **＋ New Note → Order Sync & Grouping → Install Bridge** (or compile [`bridges/mt4/Tredfolio_OrderBridge.mq4`](bridges/mt4/Tredfolio_OrderBridge.mq4) yourself).
5. Open **🤖 AI Review** to build your first strategy or let your favorite AI classify & review your latest trades automatically.

> **Note on Windows SmartScreen:** Tredfolio is built by an independent developer. If Windows SmartScreen displays a standard "Unknown Publisher" prompt on first launch, click **More info → Run anyway** after verifying the official SHA-256 hash.

---

## Feedback, Roadmap & Support

- 🐛 **Bug Reports & Feature Requests**: Open an issue in the [Issues](../../issues) tab.
- 🌐 **Official Website**: [https://tredfolio.com](https://tredfolio.com)
- 📧 **Direct Support**: `support@tredfolio.com`

---

> *Disclaimer: Tredfolio is strictly a local personal trade journaling, historical data review, and risk-discipline software tool. It does not provide financial advice, trade signals, brokerage services, or fund custody.*
