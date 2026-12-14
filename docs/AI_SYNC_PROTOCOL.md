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
