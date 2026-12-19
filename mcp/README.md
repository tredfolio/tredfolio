# Tredfolio Local MCP Server & Read-Only Research CLI (`v2.3.0` · MIT Open-Source)

> Zero-dependency Python 3.10+ **Model Context Protocol (MCP) Server + JSON CLI** giving **Claude Desktop, Cursor, Windsurf, ChatGPT Agents, DeepSeek, and autonomous trading research pipelines** direct, strictly read-only programmatic access to a trader's local **Tredfolio** SQLite vault (`notes.db?mode=ro`), `AI_TRADER_MEMORY.md`, `strategies_snapshot.json`, `prism_blind_oos_only.json`, and `ai_inbox/`.

## Exposed MCP Tools (`10` Tools — Read-Only SQLite + Safe Self-Audited Inbox)

| Tool | Access Mode | Purpose |
| :--- | :--- | :--- |
| `get_trader_memory` | Read-Only | Reads local `AI_TRADER_MEMORY.md` permanent memory & Black-Box integrity status |
| `search_strategies_by_regime` | Read-Only | Queries archived strategy versions (`v1.0 → v1.2`) by market regime, volatility, symbol, or indicator |
| `list_pending_orders` | Read-Only | Lists recent broker-synced orders waiting for structured review |
| `query_trades` | **Read-Only SQLite** | Filters `notes.db` (`mode=ro`) by symbol, date, strategy/version, regime/tag, agent ID, live/demo scope, or outcome — with `sanitize_privacy=true` to strip real dollar amounts, lots, broker, and tickets |
| `get_strategy_performance_breakdown` | **Read-Only SQLite** | Computes win rate, profit factor, expectancy R, max drawdown R, per-regime stats, and chronological **70% In-Sample vs 30% Out-of-Sample** split |
| `get_habit_and_loss_audit` | **Read-Only SQLite** | Ranks most costly recurring habit/emotion tags, discipline compliance %, and strongest edge pockets across symbols, timeframes, and multi-agent accounts |
| `list_hypothesis_clusters` | **Read-Only SQLite** | Lists Prism Plan open-schema N-dimensional profit/loss hypothesis clusters, Live vs. Virtual OOS counts, Wilson 95% CI, Z-score, decay warnings, and isolated `prism_blind_oos_only.json` path |
| `submit_review_draft_to_inbox` | Safe Draft | Drops concurrent-safe `TREDFOLIO_AI_SYNC_V2` review, open-trade `preRegisteredPrisms`, or strategy-upgrade draft into `ai_inbox/` with 6-point pre-commit self-audit & `self_audit_notes` guardrails |
| `submit_pattern_draft_to_inbox` | Safe Draft | Queues AI-mined normalized K-line curves (green Opportunity or red Avoidance slices) into `ai_inbox/` for 0ms OHLC synthesis |
| `submit_hypothesis_draft_to_inbox` | Safe Draft | Queues new Prism N-dimensional hypotheses (`>=100` closed trades, `k >= 12`) or post-anchor blind OOS observations into `ai_inbox/` with `self_audit_notes` guardrails |

---

## 1. MCP Client Setup (Zero `pip install` Required)

```json
{
  "mcpServers": {
    "tredfolio": {
      "command": "python",
      "args": ["C:/path/to/tredfolio/mcp/tredfolio_mcp_server.py"],
      "env": {
        "TREDFOLIO_DATA_DIR": ""
      }
    }
  }
}
```

## 2. Direct JSON CLI Mode (For Python Bots, EA Test Loops & Non-MCP Agents)

```bash
# Query XAUUSD trades with privacy sanitization (hides dollar amounts & broker, keeps R-multiples & reasoning)
python mcp/tredfolio_mcp_server.py --cli query-trades --symbol XAUUSD --sanitize

# Evaluate strategy v1.0 vs v1.1 with chronological 70/30 In-Sample vs Out-of-Sample stability split
python mcp/tredfolio_mcp_server.py --cli strategy-breakdown --strategy "Gold S/R Breakout" --scope live

# Audit recurring habit leaks & multi-agent demo sandbox runs
python mcp/tredfolio_mcp_server.py --cli habit-audit --scope all

# Inspect Prism Plan N-dimensional hypothesis pool & blind-OOS readiness
python mcp/tredfolio_mcp_server.py --cli hypotheses
```

---

## Hard Security, Black-Box & Compliance Guarantees
- **Strict SQLite `mode=ro` URI**: Impossible for any AI agent to corrupt or overwrite `notes.db`.
- **Tamper-Proof Black-Box Enforcement**: Tredfolio Desktop enforces append-only reviews, immutable discipline flags, closed-trade cross-version locks, 14-field HMAC-SHA256 seals, and an external DPAPI deletion ledger.
- **0 outbound network calls · 0 broker passwords · 0 order-execution functions**.
- **Privacy Sanitizer**: Optional `sanitize_privacy=true` / `--sanitize` hides dollar PnL, lot sizes, broker names, and ticket IDs before sending data to external cloud LLMs.
- Strictly a personal local historical research and audit layer — never financial advice, never trade signals.
