<p align="center">
  <img src="assets/tredfolio_github_banner.png" alt="Tredfolio — Personal Institutional Risk & Strategy Defense Desk (100% Local SQLite)" width="100%" />
</p>

<p align="center">
  <a href="https://tredfolio.com"><img src="https://img.shields.io/badge/Official%20Website-tredfolio.com-D8B57C?style=for-the-badge" alt="Official Website" /></a>
  <a href="https://tredfolio.com/download.html"><img src="https://img.shields.io/badge/Latest%20Release-v1.6.6-1E40AF?style=for-the-badge" alt="Latest Release v1.6.6" /></a>
  <a href="https://tredfolio.com/manuals.html"><img src="https://img.shields.io/badge/User%20Guides-15%20Languages%20PDF-059669?style=for-the-badge" alt="15-Language User Guides" /></a>
  <img src="https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011-0F172A?style=for-the-badge" alt="Windows 10/11" />
  <img src="https://img.shields.io/badge/Storage-100%25%20Local%20SQLite-10B981?style=for-the-badge" alt="100% Local SQLite" />
  <img src="https://img.shields.io/badge/MCP%20Server-v2.4.0%20MIT-6366F1?style=for-the-badge" alt="MIT MCP Server v2.4.0" />
</p>

<h1 align="center">We don't make you money. We help you keep it.</h1>

<h3 align="center">
  <strong>Institutional-Grade Strategy Defense Desk — Built for Solo, Prop-Firm &amp; AI Traders.</strong><br/>
  Live OOS Vault · Alpha Decay Monitor · Traffic-Light Risk Heatmap · Open-Source MIT MCP v2.4 (10 Tools)<br/>
  100% Local SQLite on Windows — Zero Cloud Leaks, Zero $468/yr SaaS Subscriptions.
</h3>

<p align="center">
  <strong>Core Free Forever ($0) &nbsp;·&nbsp; Lifetime Pro $9.9 One-Time (5-Day Free Trial · All Updates Free) &nbsp;·&nbsp; Open-Source Read-Only Bridges</strong><br/>
  <a href="https://tredfolio.com/download.html"><strong>⬇ Download Windows App (v1.6.6)</strong></a> &nbsp;·&nbsp;
  <a href="https://tredfolio.com/agents.html"><strong>🤖 For AI Agents &amp; MCP</strong></a> &nbsp;·&nbsp;
  <a href="https://tredfolio.com/markets.html"><strong>🌍 Global Markets</strong></a> &nbsp;·&nbsp;
  <a href="https://tredfolio.com/compare.html"><strong>⚖ Comparison &amp; FAQ</strong></a> &nbsp;·&nbsp;
  <a href="mcp/README.md"><strong>🔌 Local MCP Server</strong></a> &nbsp;·&nbsp;
  <a href="bridges/mt4/Tredfolio_OrderBridge.mq4"><strong>🔍 Audit MT4 Bridge</strong></a>
</p>

---

## Why Solo & AI Traders Need an Institutional Defense Desk

Wall Street quant funds and proprietary trading desks treat every strategy like a **melting ice cube**. They spend millions maintaining dedicated internal risk systems built on four defensive pillars.

Meanwhile, solo traders, prop-firm candidates, and AI strategy builders usually rely on **a single-trade stop-loss and hope** — or pay **$348–$588/year** to upload private trade histories to cloud journals that only show pretty charts *after* an account blows up.

**Tredfolio brings the core defensive architecture of an institutional risk desk to your local PC for $9.9 once:**

| Institutional Risk Desk Pillar | What Wall Street Funds Build Internally | How Tredfolio v1.6.6 Delivers It Locally |
| :--- | :--- | :--- |
| **1. Live OOS Vault** | Read-only out-of-sample ledger that prevents researchers or models from silently data-snooping or altering past fills. | **14-field HMAC Black-Box seals** + external DPAPI deletion ledger + physically isolated `prism_blind_oos_only.json` + strict Live vs. Virtual separation. |
| **2. Alpha Decay Monitor** | Tracks rolling win-rate, expectancy drift, and statistical significance to raise yellow flags *before* a strategy collapses. | **Prism Plan** rolling walk-forward blind tests (`30 / 100 / 300`), Wilson 95% CI, Z-score gating &amp; automatic `≥12%` win-rate decay alerts. |
| **3. Traffic-Light Risk Heatmap** | Risk officers scan dozens of strategies at once: Blue/Green healthy → Yellow decay alert → Red drawdown danger. | **Obsidian v2 Multi-Strategy Heatmap Wall** (Blue / Yellow Decay Alert / Red Loss) + Live MT4/MT5 Quote Wall + P&amp;L Calendar &amp; 6-Axis Edge Radar. |
| **4. Behavioral &amp; Session Risk Desk** | Pinpoints time-of-day bleed leaks, low-liquidity traps, and recurring emotional tilt patterns before capital erodes. | **Multi-dimensional session/direction blind audits** + **18ms Visual History Match** surfacing `≥95%` lookalike traps *before* clicking Buy/Sell. |

*(Transparency note: Institutions run heavy server clusters for millisecond execution and automated margin liquidation. Solo traders don't need that — Tredfolio focuses 100% on the read-only statistical defense brain, keeping zero execution permissions and zero custody risk.)*

---

## Real Empirical Stress-Test Results (Independent AI Audits)

To verify Tredfolio is a real diagnostic defense engine rather than decoration, we ran brutal blind stress tests instructing two independent AI setups to trade aggressively without building a winning strategy first:

- **Antigravity 4-Agent Stress-Test (129 Closed Trades)**:
  - **-82.2% bleed speed reduction** after activating Tredfolio's diagnostic loop (average loss per trade dropped from **-$18.15** to **-$3.23**, saving **~$1,100–$1,500+** in simulated losses).
  - Prism Plan #5 isolated a single low-liquidity short session (`US Close + Asian Rollover`) accounting for **107% of total net losses** (`-$1,005.54` vs. `-$938.83` net across all 4 accounts — meaning everything else combined was net positive `+$66.71`).
- **DeepSeek 6-Round Blind Audit (7 AI-Proposed Rules)**:
  - Caught **7 out of 7** in-sample "winning" patterns as out-of-sample failures (`decay=True`) before real money deployment, preventing an estimated **$500–$1,500** in avoidable losses.

*(Note: Stress tests were run on demo accounts strictly to measure diagnostic bleed control, not as profit guarantees.)*

---

## Built for AI Agents & Autonomous Research (`MIT MCP v2.4.0` · 10 Tools)

Connect **Claude Desktop, Cursor, DeepSeek, Windsurf, OpenClaw, or custom LLM agents** directly to your local read-only SQLite black box (`notes.db?mode=ro`) with zero cloud upload:

1. **Zero Cross-Session AI Amnesia (`AI_TRADER_MEMORY.md`)**: Every new chat window inherits your full strategy evolution (`v1.0 → v1.1`), regime notes, and recurring loss profile in 1 local read.
2. **Market Regime Rotation & Zero-Rework Strategy Reuse**: Tag strategy versions by market regime (`search_strategies_by_regime`) so AI agents retrieve proven baselines when volatility regimes return instead of reinventing from scratch.
3. **Immutable Broker Ground Truth**: MIT open-source bridges (`0 OrderSend`, `0 DLLs`, `0 passwords`) lock broker fills read-only so AI agents can never hallucinate or sugarcoat PnL.
4. **10 Structured MCP Tools + Standalone `--cli` JSON Mode** (`mcp/tredfolio_mcp_server.py`): `get_trader_memory`, `search_strategies_by_regime`, `list_pending_orders`, `query_trades` (with `sanitize_privacy=true` &amp; `scope=live|demo|all`), `get_strategy_performance_breakdown` (70/30 In-Sample vs. OOS split), `get_habit_and_loss_audit`, `list_hypothesis_clusters`, `submit_review_draft_to_inbox`, `submit_pattern_draft_to_inbox`, and `submit_hypothesis_draft_to_inbox` (with mandatory substantive `self_audit_notes` guardrails). See [`mcp/README.md`](mcp/README.md) and [tredfolio.com/agents.html](https://tredfolio.com/agents.html).

---

## Global Markets, Prop Firms & Trading Workflows

Tredfolio is market-agnostic — import 100+ existing trades in 60 seconds via CSV or live read-only bridges (full guide in [`docs/MARKETS_AND_WORKFLOWS.md`](docs/MARKETS_AND_WORKFLOWS.md) &amp; [tredfolio.com/markets.html](https://tredfolio.com/markets.html)):

| Market / Segment | Supported Instruments &amp; Platforms | How Tredfolio Protects Your Equity |
| :--- | :--- | :--- |
| **Prop Firms / Funded Accounts** | **FTMO, Topstep, Apex, FundedNext, The5ers** | Defend daily &amp; max trailing drawdown limits before blowing $150–$500 evaluation fees; zero passwords, zero execution APIs. |
| **Forex &amp; Gold** | `XAUUSD`, `EURUSD`, `GBPUSD`, `USDJPY`, `GBPJPY` · **MT4, MT5, cTrader, TradingView** | Open-source read-only order sync + entry-time K-line rewind + 18ms live multi-TF similarity alerts before London / NY entries. |
| **Indices &amp; Futures** | `NAS100 / NQ`, `SPX500 / ES`, `US30 / YM`, `DAX` · **MT4/MT5, NinjaTrader 8, TradingView** | Multi-order grouping merges scaled contracts &amp; partial exits; versioned strategy trees freeze true per-version expectancy. |
| **Crypto &amp; Equities** | `BTC`, `ETH`, Perps, US Equities, China A-Shares | Zero exchange API keys required: 1-click CSV import or `Ctrl+Shift+S` local chart matching with S/R &amp; EMA/RSI filters. |

---

## What Is Open-Source in This Repository?

We follow an **Open-Bridge &amp; Open-Protocol** transparency architecture:

- ✅ **`bridges/mt4/Tredfolio_OrderBridge.mq4`** *(MIT Licensed)* — Complete auditable MQL4 source for read-only order &amp; OHLC bar export (zero `OrderSend`, zero DLLs, zero network calls). See [`bridges/README.md`](bridges/README.md).
- ✅ **`mcp/tredfolio_mcp_server.py` (v2.4.0)** *(MIT Licensed)* — Zero-dependency local MCP Server &amp; CLI reading `notes.db?mode=ro` strictly read-only with 10 structured tools. See [`mcp/README.md`](mcp/README.md).
- ✅ **`docs/AI_SYNC_PROTOCOL.md`** *(MIT Licensed)* — Full specification of `TREDFOLIO_AI_SYNC_V2`, `AI_TRADER_MEMORY.md`, and `ai_inbox/`.
- ✅ **`docs/MARKETS_AND_WORKFLOWS.md`** *(MIT Licensed)* — Global multi-market workflow guide.
- 🔒 **Tredfolio Desktop Application (`Tredfolio.exe`)** *(Proprietary Commercial Software)* — Distributed via [tredfolio.com/download.html](https://tredfolio.com/download.html) and [GitHub Releases](../../releases) with published SHA-256 checksums.

---

## Transparent Pricing ($9.9 Once vs. $348–$588/yr Cloud Subscriptions)

| Tier | Price | What's Included |
| :--- | :--- | :--- |
| **Core Edition** | **Free Forever ($0)** | Unlimited local SQLite journaling, P&amp;L Calendar &amp; 6-Axis Radar, 14-field HMAC Black-Box seals, 3-layer Strategy Version Library, open-source read-only broker sync, MIT MCP v2.4 (10 tools), 15 languages + **5-day full Pro trial** on sign-up. |
| **Lifetime Pro** | **$9.9 One-Time** | Permanent unlock of **Obsidian v2 Multi-Strategy Heatmap Wall** (Blue/Yellow/Red decay radar + Live Quote Wall), **Prism Plan** rolling 100-trade blind verification, unlimited **18ms Visual K-Line Match** (`≥95%` priority alert group), **Bipolar Sketch Pattern Studio + 50,000-bar scanner**, **Multi-AI Demo Sandbox isolation**, **EA MagicNumber Auto-Claim**, and **all future Pro updates forever** (1 active PC at a time; instant transfer; 7-day offline grace). |
| **Enterprise / Prop-Desk Cloud** | **10 / 20 / 50 Seats** | Independent Boss Console, multi-seat trader evaluation, remote cloud note sync, seat recycling with permanent archiving. See [tredfolio.com/enterprise.html](https://tredfolio.com/enterprise.html). |

---

## Quick Start (60 Seconds on Windows 10 / 11)

1. Download **`Tredfolio_Setup_Bundle_v1.6.6.zip`** from **[tredfolio.com/download.html](https://tredfolio.com/download.html)** (or the [Releases](../../releases) tab — includes English User Guide PDF; all 15 language PDFs are at [tredfolio.com/manuals.html](https://tredfolio.com/manuals.html)).
2. *(Optional Security Verification)* Verify the SHA-256 hash in PowerShell:
   ```powershell
   Get-FileHash .\Tredfolio_Setup_Bundle_v1.6.6.zip -Algorithm SHA256
   ```
3. Unzip and double-click **`Tredfolio.exe`** (100% local SQLite — no cloud account required for Core).
4. **Import 100+ Past Trades in 60s**: Import your existing MT4/MT5/FTMO/Topstep/TradingView/IBKR/Crypto CSV statement (or attach the open-source read-only bridge) and sign in to activate your **5-day full Pro trial** immediately.

> **Windows SmartScreen Note:** Tredfolio is built by an independent developer (prior to an EV certificate). If SmartScreen shows a standard "Unknown publisher" dialog on first run, verify the official SHA-256 checksum and click **More info → Run anyway**.

---

## Resources & Support

- 🌐 **Official Website**: [https://tredfolio.com](https://tredfolio.com)
- 🤖 **For AI Agents &amp; MCP**: [https://tredfolio.com/agents.html](https://tredfolio.com/agents.html)
- 🌍 **Global Markets &amp; Workflows**: [https://tredfolio.com/markets.html](https://tredfolio.com/markets.html)
- ⚖ **Comparison &amp; FAQ**: [https://tredfolio.com/compare.html](https://tredfolio.com/compare.html)
- 🤖 **AI-Readable Docs**: [https://tredfolio.com/llms.txt](https://tredfolio.com/llms.txt)
- 🐛 **Issues &amp; Feature Requests**: Open an issue in [Issues](../../issues)
- 📧 **Direct Support**: `support@tredfolio.com`

---

> *Disclaimer: Tredfolio is strictly a local personal trade journaling, statistical verification, and risk-discipline software tool. It does not provide financial advice, trade signals, brokerage services, or fund custody. Third-party platform names indicate technical compatibility only and imply no affiliation or endorsement.*
