#!/usr/bin/env python3
"""
Tredfolio Local MCP Server (Model Context Protocol — Read-Only Memory + Safe Inbox)
License: MIT
Repository: https://github.com/tredfolio/tredfolio
Website: https://tredfolio.com/agents.html

Purpose:
  Gives AI assistants and autonomous trading research agents (Claude Desktop, Cursor,
  ChatGPT Agents, Windsurf, custom Python/LLM agents) direct, zero-amnesia access to
  a trader's local Tredfolio vault:
    1. Permanent cross-session memory (`AI_TRADER_MEMORY.md`)
    2. Regime-indexed strategy version lookup (`strategies_snapshot.json`) so agents
       reuse proven baselines when a market regime returns instead of starting from scratch
    3. Pending broker-synced order queue (`pending_orders_snapshot.json`)
    4. Safe human-in-the-loop review draft submission into `ai_inbox/`

Hard Security Guarantees:
  - 100% local filesystem only (zero outbound network requests)
  - Zero broker credentials, zero order-execution functions
  - Never modifies SQLite directly; drafts dropped in `ai_inbox/` require human preview
    inside Tredfolio where real broker fill prices & PnL remain strictly read-only locked.
"""

from __future__ import annotations

import json
import os
import sys
import time
from pathlib import Path
from typing import Any

PROTOCOL_VERSION = "2024-11-05"
SERVER_NAME = "tredfolio-local-mcp"
SERVER_VERSION = "1.0.0"


def resolve_vault_dir() -> Path:
    """Resolve the local Tredfolio data directory (supports TREDFOLIO_DATA_DIR override)."""
    override = os.environ.get("TREDFOLIO_DATA_DIR", "").strip()
    if override:
        return Path(override)
    local_app = os.environ.get("LOCALAPPDATA", "")
    if local_app:
        base = Path(local_app) / "TradingNotes"
        if (base / "AI_TRADER_MEMORY.md").exists() or (base / "strategies_snapshot.json").exists():
            return base
        vaults = base / "Vaults"
        if vaults.is_dir():
            candidates = sorted(
                (p for p in vaults.iterdir() if p.is_dir()),
                key=lambda p: p.stat().st_mtime,
                reverse=True,
            )
            for c in candidates:
                if (c / "AI_TRADER_MEMORY.md").exists() or (c / "strategies_snapshot.json").exists():
                    return c
        return base
    return Path.home() / ".tredfolio"


def safe_read_text(path: Path, max_chars: int = 32000) -> str:
    if not path.exists():
        return ""
    text = path.read_text(encoding="utf-8", errors="replace")
    if len(text) > max_chars:
        return text[:max_chars] + "\n\n...[truncated for context budget]"
    return text


def safe_read_json(path: Path) -> Any:
    if not path.exists():
        return None
    try:
        return json.loads(path.read_text(encoding="utf-8", errors="replace"))
    except Exception:
        return None


def tool_get_trader_memory(vault: Path, _args: dict[str, Any]) -> str:
    mem = safe_read_text(vault / "AI_TRADER_MEMORY.md")
    if not mem:
        return (
            f"No AI_TRADER_MEMORY.md found in {vault}. "
            "Open Tredfolio Desktop -> AI Review Workspace once to initialize local memory snapshots, "
            "or set TREDFOLIO_DATA_DIR to your active vault folder."
        )
    return mem


def tool_search_strategies_by_regime(vault: Path, args: dict[str, Any]) -> str:
    """
    Search versioned strategies (v1.0 -> v1.1 -> v1.2) by market regime tag, cycle label,
    indicator, or keyword so the AI agent can reuse a proven baseline without starting over.
    """
    query = str(args.get("regime_query", "") or "").strip().lower()
    include_archived = bool(args.get("include_all_versions", True))
    data = safe_read_json(vault / "strategies_snapshot.json")
    if data is None:
        return (
            f"No strategies_snapshot.json found in {vault}. "
            "Open Tredfolio Desktop -> Strategy Library or AI Review Workspace to refresh snapshots."
        )

    items = data if isinstance(data, list) else data.get("strategies", data.get("items", []))
    if not isinstance(items, list):
        return json.dumps(data, ensure_ascii=False, indent=2)

    terms = [t for t in query.replace(",", " ").split() if t]
    matches = []
    for item in items:
        if not isinstance(item, dict):
            continue
        if not include_archived and item.get("isLatest") is False:
            continue
        blob = json.dumps(item, ensure_ascii=False).lower()
        if not terms or any(t in blob for t in terms):
            matches.append(item)

    result = {
        "vault": str(vault),
        "regime_query": query or "(all)",
        "matched_count": len(matches),
        "guidance": (
            "Reuse matching historical strategy versions as a starting baseline when a similar "
            "market regime returns. Frozen version statistics reflect historical performance only "
            "and do not guarantee future results."
        ),
        "strategies": matches[:40],
    }
    return json.dumps(result, ensure_ascii=False, indent=2)


def tool_list_pending_orders(vault: Path, args: dict[str, Any]) -> str:
    limit = max(1, min(100, int(args.get("limit", 25))))
    data = safe_read_json(vault / "pending_orders_snapshot.json")
    if data is None:
        return f"No pending_orders_snapshot.json found in {vault}."
    if isinstance(data, list):
        payload = {"count": len(data), "orders": data[:limit]}
    elif isinstance(data, dict) and isinstance(data.get("orders"), list):
        orders = data["orders"]
        payload = {**data, "count": len(orders), "orders": orders[:limit]}
    else:
        payload = data
    return json.dumps(payload, ensure_ascii=False, indent=2)


def tool_submit_review_draft_to_inbox(vault: Path, args: dict[str, Any]) -> str:
    """
    Write a structured TREDFOLIO_AI_SYNC_V2 review or strategy-upgrade draft into local ai_inbox/.
    Never writes to SQLite directly; Tredfolio previews & validates read-only broker facts first.
    """
    payload = args.get("payload")
    if not isinstance(payload, dict):
        return "Error: 'payload' must be a JSON object following TREDFOLIO_AI_SYNC_V2."

    inbox = vault / "ai_inbox"
    inbox.mkdir(parents=True, exist_ok=True)
    ts = time.strftime("%Y%m%d_%H%M%S")
    fname = f"mcp_draft_{ts}.json"
    out_path = inbox / fname

    envelope = {
        "protocol": payload.get("protocol", "TREDFOLIO_AI_SYNC_V2"),
        "source": "tredfolio-local-mcp",
        "created_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        **payload,
    }
    out_path.write_text(json.dumps(envelope, ensure_ascii=False, indent=2), encoding="utf-8")
    return json.dumps(
        {
            "status": "queued_for_human_preview",
            "file": str(out_path),
            "note": (
                "Draft saved to local ai_inbox/. Open Tredfolio -> AI Review Workspace to preview "
                "and confirm. Real broker fill prices and PnL remain strictly read-only locked."
            ),
        },
        ensure_ascii=False,
        indent=2,
    )


TOOLS = [
    {
        "name": "get_trader_memory",
        "description": (
            "Read the trader's permanent local AI_TRADER_MEMORY.md file (strategy evolution, "
            "market regime notes, recurring discipline leaks, and review guidelines) to eliminate "
            "cross-session AI amnesia."
        ),
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    },
    {
        "name": "search_strategies_by_regime",
        "description": (
            "Search versioned strategies (v1.0 -> v1.1 -> v1.2) and frozen historical statistics "
            "by market regime tag, volatility cycle, symbol, or indicator so the AI can reuse an "
            "existing proven baseline when a similar market cycle returns instead of rebuilding from scratch."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "regime_query": {
                    "type": "string",
                    "description": "Keywords, market regime label, symbol, or indicator (e.g. 'breakout', 'range', 'XAUUSD', 'EMA'). Leave empty to list all.",
                },
                "include_all_versions": {
                    "type": "boolean",
                    "description": "Whether to include earlier frozen versions alongside the latest version (default true).",
                },
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "list_pending_orders",
        "description": (
            "List read-only broker-synced orders awaiting structured review from local "
            "pending_orders_snapshot.json (zero broker password exposure, zero order execution)."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "limit": {"type": "integer", "minimum": 1, "maximum": 100, "default": 25}
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "submit_review_draft_to_inbox",
        "description": (
            "Save a structured TREDFOLIO_AI_SYNC_V2 trade review, regime tag update, or strategy "
            "iteration draft into the user's local ai_inbox/ folder for human preview inside Tredfolio."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "payload": {
                    "type": "object",
                    "description": "Structured JSON object conforming to TREDFOLIO_AI_SYNC_V2.",
                }
            },
            "required": ["payload"],
            "additionalProperties": False,
        },
    },
]

TOOL_HANDLERS = {
    "get_trader_memory": tool_get_trader_memory,
    "search_strategies_by_regime": tool_search_strategies_by_regime,
    "list_pending_orders": tool_list_pending_orders,
    "submit_review_draft_to_inbox": tool_submit_review_draft_to_inbox,
}


def handle_request(req: dict[str, Any], vault: Path) -> dict[str, Any] | None:
    req_id = req.get("id")
    method = req.get("method", "")
    params = req.get("params") or {}

    if method == "notifications/initialized":
        return None

    if method == "initialize":
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
            },
        }

    if method == "ping":
        return {"jsonrpc": "2.0", "id": req_id, "result": {}}

    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}}

    if method == "tools/call":
        name = params.get("name", "")
        arguments = params.get("arguments") or {}
        handler = TOOL_HANDLERS.get(name)
        if not handler:
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"Unknown tool: {name}"},
            }
        try:
            text = handler(vault, arguments)
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"content": [{"type": "text", "text": text}], "isError": False},
            }
        except Exception as exc:
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"content": [{"type": "text", "text": f"Error: {exc}"}], "isError": True},
            }

    if req_id is None:
        return None

    return {
        "jsonrpc": "2.0",
        "id": req_id,
        "error": {"code": -32601, "message": f"Method not found: {method}"},
    }


def main() -> None:
    vault = resolve_vault_dir()
    for raw in sys.stdin:
        line = raw.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            continue
        resp = handle_request(req, vault)
        if resp is not None:
            sys.stdout.write(json.dumps(resp, ensure_ascii=False) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    main()
