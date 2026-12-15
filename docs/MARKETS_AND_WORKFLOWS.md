# Tredfolio — Global Markets, Instruments & Trading Workflows

> Official Web Guide: https://tredfolio.com/markets.html
> Architecture Comparison & FAQ: https://tredfolio.com/compare.html
> AI-Readable Spec: https://tredfolio.com/llms-full.txt

Tredfolio is a 100% local-first Windows desktop trading journal, **18ms offline Visual K-Line Pattern Matcher**, and **Cross-AI Permanent Memory (`AI_TRADER_MEMORY.md`)** workspace. Below is how active global traders apply Tredfolio across major international markets and methodologies without monthly SaaS fees or cloud data exposure.

---

## 1. Forex (FX Currency Pairs)
- **Common Instruments**: `EURUSD`, `GBPUSD`, `USDJPY`, `GBPJPY`, `AUDUSD`, `USDCAD`, `USDCHF`, `EURJPY`
- **Supported Platforms**: MetaTrader 4 (`MT4`), MetaTrader 5 (`MT5`), `cTrader`, `TradingView`
- **Workflow**:
  1. Attach the MIT open-source read-only `Tredfolio_OrderBridge` (`.mq4` / `.mq5`) to MetaTrader — zero broker passwords, zero `OrderSend`, zero DLLs, zero outbound internet traffic.
  2. Every closed Forex trade automatically archives exact pre-entry candlestick slices (strictly stopping at `EntryAt` to prevent look-ahead bias) plus post-exit verification charts and objective Support/Resistance levels.
  3. Before entering London or New York session setups, click **Match Live K-Line** to scan years of past trades in ~18ms offline and see exact **Similarity %**, past P&L, multi-timeframe (`M15 + H1`) candlestick comparison, and your own past review notes.

## 2. Gold, Silver & Commodities
- **Common Instruments**: `XAUUSD` (Spot Gold / `GC`), `XAGUSD` (Silver), `USOIL` / `WTI` / `CL` (Crude Oil)
- **Workflow**:
  - Spot Gold (`XAUUSD`) produces frequent liquidity sweeps, stop-hunts, and breakout fakeouts.
  - Using Tredfolio's pre-trade **Visual History Match Radar**, traders spot whether the current live XAUUSD M5/M15/H1 structure closely matches past **disciplined retest wins** or past **FOMO chasing losses** — surfacing historical P&L warnings before risking capital.

## 3. Global Stock Indices & Futures
- **Common Instruments**: `NAS100` / `NQ` (Nasdaq 100), `SPX500` / `ES` (S&P 500), `US30` / `YM` (Dow Jones), `DAX` / `GER40`
- **Compatible Workflows**: `MT4/MT5`, `NinjaTrader`, `TradingView`, CSV/manual import
- **Workflow**:
  - Use **Order Sync & Grouping** to merge scaled futures contracts, partial profit takes, or session breakout legs into one structured review record.
  - Use the **3-Layer Strategy Version Library** (`v1.0 -> v1.1 -> v1.2`) to freeze historical win rates and R-multiples every time you adjust entry filters or stop rules.

## 4. Crypto & Perpetual Futures
- **Common Instruments**: `BTC` (Bitcoin), `ETH` (Ethereum), and major spot or perpetual crypto markets
- **Compatible Workflows**: `TradingView` or any exchange chart via `Ctrl+Shift+S` local snipping + CSV/manual logging
- **Workflow**:
  - Never expose risky exchange API keys.
  - Press `Ctrl+Shift+S` inside Tredfolio's **Manual Match** panel to snip live multi-timeframe charts (`M15` + `H1` + `H4`), apply optional EMA/RSI/MACD or Support/Resistance filters, and match locally against your historical trade vault in milliseconds.

## 5. US Equities & Options
- **Common Scope**: US day trading, momentum, swing equities, ETFs, and options review
- **Compatible Workflows**: CSV/manual import + pre/post-entry chart snipping
- **Workflow**:
  - Archive decision charts, verification charts, and emotional habit tags (chasing extended moves, moving stops, cutting winners early).
  - Run weekly coaching sessions with ChatGPT, Claude, DeepSeek, or Gemini via `AI_TRADER_MEMORY.md` without losing context across chat windows.

## 6. Funded & Prop-Firm Account Evaluations
- **Target Scope**: Individual evaluation traders and proprietary trading teams managing strict daily drawdown limits
- **Workflow**:
  - Strict compliance safety: zero broker password entry, zero order execution functions, zero external DLLs.
  - Pre-trade visual loss warnings and habit attribution rankings help protect daily drawdown limits and stop revenge trading during evaluations.

## 7. Trading Styles & Methodologies
- **Price Action & Market Structure**: Breakout & retest, double top/bottom, bull/bear flags, objective Support & Resistance (S/R) auto-detection.
- **Smart Money Concepts (SMC) & ICT**: Fair Value Gaps (`FVG`), Order Blocks (`OB`), Break of Structure (`BOS`), Change of Character (`CHoCH`), Liquidity Sweeps, Killzones — easily tracked across strategy versions.
- **Scalping, Day Trading & Swing Trading**: Multi-timeframe chart stacking (`M1` through `D1`) with zero future-candle leakage.
- **Expert Advisors (EA) & Algorithmic Trading**: Group multi-order EA baskets into a single event and collaborate with AI via **AI Strategy Upgrade** to iterate parameters cleanly.

---

> *Compliance Notice: Tredfolio is strictly a personal local desktop trading journal, visual chart comparison, and historical review software tool. It does not provide financial advice, trading signals, or automated order execution. Third-party platform names indicate technical compatibility only and imply no affiliation or endorsement.*
