# Tredfolio Cross-AI Sync & Persistent Memory Protocol (`TREDFOLIO_AI_SYNC_V2`)

Tredfolio acts as a **local-first, cross-AI permanent memory cartridge** so traders can switch freely between **ChatGPT, Claude, DeepSeek, Kimi, Doubao, Cursor, Antigravity**, or custom local AI agents without ever losing strategy history or discipline context.

---

## 1. Local Workspace Files Exported by Tredfolio

Whenever you open the AI Workspace or save a strategy/trade, Tredfolio refreshes four clean local files inside your account vault directory:

| File | Purpose |
| :--- | :--- |
| `AI_TRADER_MEMORY.md` | Human- & LLM-readable **Persistent Memory Capsule** (strategy evolution trail `v1.0 → v1.1`, per-version win-rate/R stats, recurring emotional/discipline leaks, and previous pre-trade promises). |
| `strategies_snapshot.json` | Structured JSON snapshot of all latest strategy profiles, fixed indicators, parameters, entry rules, and risk rules. |
| `pending_orders_snapshot.json` | Recent local personal trades (strictly excluding commercial purchased packs). Broker-synced prices, timestamps, PnL, and ticket IDs are flagged `isBrokerReadOnly: true`. |
| `ai_inbox/` | Drop folder for local file-writing AI agents. Place any confirmed `.json` payload here; in Tredfolio, click **Scan Local AI File** to preview every strategy & review summary and confirm commit. |

---

## 2. Hard Guardrails for Any AI Agent

1. **Strategy First, Orders Second**: Establish or confirm the trader's strategy rules and fixed indicators before classifying orders. Once saved, never make the user re-type fixed strategy indicators on every trade.
2. **Broker Read-Only Lock**: Never alter `entry`, `exitPrice`, `entryAt`, `exitAt`, `realizedPnl`, or `brokerTicketId` from broker-synced records. Tredfolio automatically intercepts and preserves real broker numbers if an AI hallucinates a mismatch.
3. **Human Confirmation Gate**: Always summarize proposed strategies, version upgrades, and per-order notes in plain language and wait for explicit user confirmation before writing to `ai_inbox/` or outputting the final JSON block.
4. **No Financial Advice**: Tredfolio protocols are strictly for objective historical review and execution discipline — never trade signals.

---

## 3. Standard `TREDFOLIO_AI_SYNC_V2` JSON Schema

```json
{
  "schemaVersion": "2.0",
  "strategies": [
    {
      "strategyKey": "",
      "name": "Gold M30 Dual-MA Pullback",
      "defaultSymbol": "XAUUSD",
      "defaultTimeframe": "M30",
      "entryRules": "Trend confirmed by MA108/MA216 slope alignment on M30; enter on pullback to MA108.",
      "riskRules": "Close-confirmed stop loss beyond MA108; take profit 3 USD ahead of nearest S/R zone; fixed 0.01 lot.",
      "changeNote": "Initial v1.0 baseline",
      "indicators": [
        {
          "name": "MA108",
          "parameters": "Period=108 | Simple | Close",
          "clues": "Primary pullback trigger & close-confirmed invalidation level"
        }
      ]
    }
  ],
  "reviews": [
    {
      "noteId": "73",
      "brokerTicketId": "207795831",
      "strategyName": "Gold M30 Dual-MA Pullback",
      "strategyVersion": "",
      "symbol": "XAUUSD",
      "direction": "Short",
      "status": "Closed",
      "timeframe": "M30",
      "marketRegime": "Trending",
      "tradingSession": "NY Session",
      "newsContext": "No Major News",
      "auditGrade": "A-Disciplined Win",
      "isDisciplineBreak": false,
      "emotionTags": [],
      "tags": ["Pullback", "MA108"],
      "indicators": [],
      "nextAction": "Wait for M30 candle close confirmation before adjusting stop.",
      "memo": "Clean entry on MA108 retest during NY open. Respected planned stop and exited cleanly ahead of support."
    }
  ]
}
```

### Multi-AI Tolerant Parsing (`v1.5.7+`)

Starting in **v1.5.7**, Tredfolio also includes a tolerant fallback parser so even if an LLM emits `entryRules` as a JSON array, splits risk rules into nested `stopLossRules` / `takeProfitRules` / `positionSizing` objects, or uses alias keys (`symbol`, `params`, `usage`, `orders`), Tredfolio cleanly normalizes and previews every field with zero data loss.

---

## 4. Regime-Indexed Strategy Reuse (Zero-Rework AI Workflow Efficiency)

When AI assistants or autonomous trading research agents build and refine strategies, a strategy that stops performing when volatility shifts is rarely "broken"—the **market regime** (`marketRegime`, e.g., `Trending Breakout`, `Choppy Range`, `High-Volatility Expansion`, `Pre-News Compression`) has rotated.

Instead of burning tokens and compute reinventing strategies from scratch whenever market cycles shift, AI agents can use Tredfolio as a **Regime-Indexed Strategy Archive**:

1. **Tag & Define Regimes**: Every archived strategy version (`v1.0 → v1.1 → v1.2`) and trade review records explicit `marketRegime` labels, regime definitions, fixed indicators, and permanently frozen historical statistics (trade count, win rate, R-multiple).
2. **Detect Returning Cycles & Retrieve Proven Baselines**: When the AI detects that current market structure matches a previously archived regime, it queries `strategies_snapshot.json` (directly or via `mcp/tredfolio_mcp_server.py` → `search_strategies_by_regime`) to retrieve the exact regime-matched strategy baseline immediately.
3. **Iterate Directly Without Starting Over**: Build `v1.2` cleanly on top of the archived baseline instead of re-deriving rules from zero, while Tredfolio keeps all prior version metrics frozen for objective A/B comparison.

---

## 5. Native Model Context Protocol (`MCP`) Integration

An official zero-dependency MIT open-source MCP server is included at [`mcp/tredfolio_mcp_server.py`](../mcp/tredfolio_mcp_server.py) (see [`mcp/README.md`](../mcp/README.md)):

- `get_trader_memory` — Loads `AI_TRADER_MEMORY.md` to eliminate cross-session AI amnesia.
- `search_strategies_by_regime` — Queries `strategies_snapshot.json` by market regime tag, cycle label, symbol, or indicator.
- `list_pending_orders` — Reads broker-synced fills awaiting structured review.
- `submit_review_draft_to_inbox` — Drops a `TREDFOLIO_AI_SYNC_V2` draft into `ai_inbox/` for human preview inside Tredfolio (never writes SQLite directly; never executes trades).

