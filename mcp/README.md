# Tredfolio Local MCP Server (MIT Open-Source · Read-Only + Safe Inbox)

> Zero-dependency Python 3.10+ Model Context Protocol (MCP) server connecting **Claude Desktop, Cursor, Windsurf, ChatGPT Agents, and autonomous trading research agents** directly to your local **Tredfolio** vault (`AI_TRADER_MEMORY.md`, `strategies_snapshot.json`, `pending_orders_snapshot.json`, and `ai_inbox/`).

## Why AI Trading Agents Pair With Tredfolio

When an AI assistant or autonomous research agent helps analyze markets, design strategies, or audit trades, four engineering bottlenecks degrade workflow efficiency and decision reliability:

1. **Market Regime Rotation & Zero-Rework Strategy Reuse**  
   A strategy that pauses working when volatility shifts is rarely "bad"—the **market regime** changed. Tredfolio archives every strategy version (`v1.0 → v1.1 → v1.2`) with **Market Regime Tags**, regime definitions, and permanently frozen historical win rates / R-multiples. When an AI detects a returning market cycle, it calls `search_strategies_by_regime` to retrieve the proven baseline immediately and iterate on top of it—saving tokens, compute, and research time instead of reinventing from scratch.
2. **Zero Cross-Session Amnesia (`AI_TRADER_MEMORY.md`)**  
   Every new AI session inherits the trader's full strategy lineage, regime notes, and recurring mistake profile in one call (`get_trader_memory`).
3. **Immutable Read-Only Broker Ground Truth (Anti-Hallucination)**  
   MT4/MT5/cTrader/NinjaTrader fills sync via Tredfolio's MIT open-source read-only bridges (`0 OrderSend`, `0 DLLs`, `0 passwords`) and stay permanently read-only locked—eliminating PnL hallucination and accidental order execution risk.
4. **Human-in-the-Loop Safe Inbox (`ai_inbox/`)**  
   Draft reviews and strategy upgrade proposals are dropped into `ai_inbox/` via `submit_review_draft_to_inbox` and always previewed by the human trader inside Tredfolio before saving.

---

## Exposed MCP Tools

| Tool | Access Mode | Purpose |
| :--- | :--- | :--- |
| `get_trader_memory` | Read-Only | Reads local `AI_TRADER_MEMORY.md` permanent memory |
| `search_strategies_by_regime` | Read-Only | Queries `strategies_snapshot.json` by market regime tag, cycle, symbol, or indicator |
| `list_pending_orders` | Read-Only | Reads broker-synced orders waiting for review from `pending_orders_snapshot.json` |
| `submit_review_draft_to_inbox` | Safe Draft | Drops a `TREDFOLIO_AI_SYNC_V2` JSON draft into local `ai_inbox/` for human confirmation |

---

## Quick Setup (Zero `pip install` Required)

Requires only **Python 3.10+** and **Tredfolio Desktop (v1.5.8+)** on Windows.

Add this entry to your MCP client config (e.g., Claude Desktop `claude_desktop_config.json`, Cursor `.cursor/mcp.json`, or your agent framework):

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

*(Leave `TREDFOLIO_DATA_DIR` empty to auto-detect `%LOCALAPPDATA%\TradingNotes`, or point it to a specific vault folder.)*

---

## Security & Compliance Guarantees
- **0 outbound network calls** — pure local stdio JSON-RPC 2.0.
- **0 broker passwords / 0 order execution** — strictly a local historical memory, regime-indexed strategy catalog, and review-audit layer.
- Tredfolio is strictly personal desktop trading review and workflow software; it does not provide financial advice, trade signals, or profit guarantees.
