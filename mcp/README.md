# Tredfolio Local MCP Server & Read-Only Research CLI (`v2.0.0` · MIT Open-Source)

> Zero-dependency Python 3.10+ **Model Context Protocol (MCP) Server + JSON CLI** giving **Claude Desktop, Cursor, Windsurf, ChatGPT Agents, Grok scripts, and autonomous trading research pipelines** direct, strictly read-only programmatic access to a trader's local **Tredfolio** SQLite vault (`notes.db?mode=ro`), `AI_TRADER_MEMORY.md`, `strategies_snapshot.json`, and `ai_inbox/`.

## Exposed MCP Tools (`7` Tools — Read-Only SQLite + Safe Inbox)

| Tool | Access Mode | Purpose |
| :--- | :--- | :--- |
| `get_trader_memory` | Read-Only | Reads local `AI_TRADER_MEMORY.md` permanent memory |
| `search_strategies_by_regime` | Read-Only | Queries archived strategy versions (`v1.0 → v1.2`) by market regime, volatility, symbol, or indicator |
| `list_pending_orders` | Read-Only | Reads broker-synced orders waiting for structured review |
| `query_trades` | **Read-Only SQLite** | Filters `notes.db` (`mode=ro`) by symbol, date, strategy/version, regime/tag, agent ID, live/demo scope, or outcome — with `sanitize_privacy=true` to strip real dollar amounts, lots, broker, and tickets |
| `get_strategy_performance_breakdown` | **Read-Only SQLite** | Computes win rate, profit factor, expectancy R, max drawdown R, per-regime stats, and chronological **70% In-Sample vs 30% Out-of-Sample** split |
| `get_habit_and_loss_audit` | **Read-Only SQLite** | Ranks most costly recurring habit/emotion tags and strongest edge pockets across symbols, timeframes, and multi-agent demo accounts |
| `submit_review_draft_to_inbox` | Safe Draft | Drops concurrent-safe `TREDFOLIO_AI_SYNC_V2` JSON draft into `ai_inbox/` for human preview inside Tredfolio |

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
```

---

## Hard Security & Compliance Guarantees
- **Strict SQLite `mode=ro` URI**: Impossible for any AI agent to corrupt or overwrite `notes.db`.
- **0 outbound network calls · 0 broker passwords · 0 order-execution functions**.
- **Privacy Sanitizer**: Optional `sanitize_privacy=true` / `--sanitize` hides dollar PnL, lot sizes, broker names, and ticket IDs before sending data to external cloud LLMs.
- Strictly a personal local historical research and audit layer — never financial advice, never trade signals.
