#!/usr/bin/env python3
"""
Tredfolio Local MCP Server & Read-Only Research CLI (v2.4.0)
License: MIT
Repository: https://github.com/tredfolio/tredfolio
Website: https://tredfolio.com/agents.html

Purpose:
  Gives AI assistants, autonomous trading research agents, and Python scripts direct,
  zero-amnesia, strictly READ-ONLY programmatic access to a trader's local Tredfolio vault:
    1. Permanent cross-session memory (`AI_TRADER_MEMORY.md`)
    2. Regime-indexed strategy version lookup (`strategies_snapshot.json` + SQLite)
    3. Direct read-only SQLite (`notes.db?mode=ro`) structured queries:
       - `query_trades`: filter by symbol, date, strategy/version, regime/tag, agent/demo scope,
         with optional `sanitize_privacy=true` (hides dollar amounts, lots, broker & tickets,
         exposing pure R-multiples, points, regime, indicators, and decision reasoning).
       - `get_strategy_performance_breakdown`: computes per-version (`v1.0` vs `v1.1`) win rate,
         profit factor, expectancy R, max drawdown R, and In-Sample (70%) vs Out-of-Sample (30%) split.
       - `get_habit_and_loss_audit`: ranks most expensive recurring habit/regime leaks and best setups.
    4. Concurrent Multi-Agent safe `ai_inbox/` draft submission (`submit_review_draft_to_inbox`).
    5. Built-in `--cli` JSON command-line mode for non-MCP scripts and automated EA pipelines.

Hard Security Guarantees:
  - 100% local filesystem only (zero outbound network requests, zero pip dependencies)
  - Opens SQLite strictly in `mode=ro` read-only URI mode (cannot mutate or corrupt `notes.db`)
  - Zero broker credentials, zero order-execution functions
  - Drafts dropped in `ai_inbox/` always require human preview inside Tredfolio where real broker
    fill prices, timestamps, and PnL remain strictly read-only locked.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import re
import sqlite3
import sys
import time
import urllib.parse
from collections import defaultdict
from pathlib import Path
from typing import Any

PROTOCOL_VERSION = "2024-11-05"
SERVER_NAME = "tredfolio-local-mcp"
SERVER_VERSION = "2.4.0"

NUM_RE = re.compile(r"[-+]?\d+(?:\.\d+)?")


def normalize_direction_code(raw: str) -> str:
    s = str(raw or "").strip().lower()
    if not s:
        return "flat"
    if "多" in s or "buy" in s or "long" in s:
        return "long"
    if "空" in s or "sell" in s or "short" in s:
        return "short"
    return "flat"


def resolve_vault_dir(override_arg: str = "") -> Path:
    """Resolve active local Tredfolio vault directory."""
    override = (override_arg or os.environ.get("TREDFOLIO_DATA_DIR", "")).strip()
    if override:
        return Path(override)
    local_app = os.environ.get("LOCALAPPDATA", "")
    if local_app:
        base = Path(local_app) / "TradingNotes"
        if (base / "notes.db").exists() or (base / "AI_TRADER_MEMORY.md").exists():
            return base
        vaults = base / "Vaults"
        if vaults.is_dir():
            candidates = sorted(
                (p for p in vaults.iterdir() if p.is_dir()),
                key=lambda p: p.stat().st_mtime,
                reverse=True,
            )
            for c in candidates:
                if (c / "notes.db").exists() or (c / "AI_TRADER_MEMORY.md").exists():
                    return c
        return base
    return Path.home() / ".tredfolio"


def open_readonly_db(vault: Path) -> sqlite3.Connection | None:
    db_path = vault / "notes.db"
    if not db_path.exists():
        return None
    uri = "file:" + urllib.parse.quote(str(db_path.resolve()).replace("\\", "/"), safe="/:") + "?mode=ro"
    conn = sqlite3.connect(uri, uri=True, timeout=5.0)
    conn.row_factory = sqlite3.Row
    return conn


def table_columns(conn: sqlite3.Connection, table: str) -> set[str]:
    cur = conn.execute(f"PRAGMA table_info({table})")
    return {str(row[1]).lower() for row in cur.fetchall()}


def parse_num(raw: Any) -> float | None:
    if raw is None:
        return None
    if isinstance(raw, (int, float)):
        return float(raw) if math.isfinite(float(raw)) else None
    s = str(raw).replace(",", "").strip()
    if not s:
        return None
    m = NUM_RE.search(s)
    if not m:
        return None
    try:
        v = float(m.group(0))
        return v if math.isfinite(v) else None
    except ValueError:
        return None


def compute_realized_r(row: dict[str, Any]) -> float | None:
    entry = parse_num(row.get("entry"))
    init_sl = parse_num(row.get("initial_stop_loss"))
    cur_sl = parse_num(row.get("stop_loss"))
    ex = parse_num(row.get("exit_price"))
    if entry is None or ex is None:
        return None
    direction = str(row.get("direction") or "").strip().lower()
    is_long: bool | None = None
    if any(k in direction for k in ("buy", "long", "做多", "多")):
        is_long = True
    elif any(k in direction for k in ("sell", "short", "做空", "空")):
        is_long = False
    for sl_cand in (init_sl, cur_sl):
        if sl_cand is None or sl_cand <= 0:
            continue
        dir_long = is_long if is_long is not None else (entry > sl_cand if entry != sl_cand else None)
        if dir_long is None:
            continue
        risk = (entry - sl_cand) if dir_long else (sl_cand - entry)
        if risk > 1e-9:
            val = ((ex - entry) / risk) if dir_long else ((entry - ex) / risk)
            return round(val, 2) if math.isfinite(val) else None
    return None


def classify_outcome(row: dict[str, Any], realized_r: float | None) -> str:
    pnl = parse_num(row.get("realized_pnl"))
    if pnl is not None:
        if pnl > 0:
            return "win"
        if pnl < 0:
            return "loss"
        return "breakeven"
    if realized_r is not None:
        if realized_r > 0:
            return "win"
        if realized_r < 0:
            return "loss"
        return "breakeven"
    st = str(row.get("status") or "").lower()
    if any(k in st for k in ("止盈", "盈利", "win", "tp")):
        return "win"
    if any(k in st for k in ("止损", "亏损", "loss", "sl")):
        return "loss"
    return "open_or_pending"


def split_tags(raw: str) -> list[str]:
    if not raw:
        return []
    parts = re.split(r"[,，、;；|]+", raw)
    return [p.strip() for p in parts if p.strip()]


def safe_read_text(path: Path, max_chars: int = 32000) -> str:
    if not path.exists():
        return ""
    text = path.read_text(encoding="utf-8-sig", errors="replace")
    return text if len(text) <= max_chars else text[:max_chars] + "\n\n...[truncated for context budget]"


def safe_read_json(path: Path) -> Any:
    if not path.exists():
        return None
    try:
        return json.loads(path.read_text(encoding="utf-8-sig", errors="replace"))
    except Exception:
        return None


def fetch_local_notes(vault: Path, include_purchased: bool = False) -> list[dict[str, Any]]:
    conn = open_readonly_db(vault)
    if conn is None:
        return []
    try:
        cols = table_columns(conn, "notes")
        where = "" if include_purchased else "WHERE COALESCE(source_type, 'local') = 'local'"
        rows = [dict(r) for r in conn.execute(f"SELECT * FROM notes {where} ORDER BY journal_date ASC, id ASC").fetchall()]
        # Attach normalized indicators
        ind_map: dict[int, list[dict[str, str]]] = defaultdict(list)
        if "note_indicators" in {r[0].lower() for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}:
            for ir in conn.execute("SELECT note_id, name, parameters, clues FROM note_indicators ORDER BY note_id, position"):
                ind_map[int(ir[0])].append({"name": ir[1], "parameters": ir[2], "clues": ir[3]})
        for r in rows:
            nid = int(r["id"])
            r["indicators"] = ind_map.get(nid, [])
            r["realized_r"] = compute_realized_r(r)
            r["outcome_bucket"] = classify_outcome(r, r["realized_r"])
            r["is_demo_sandbox"] = bool(r.get("is_demo_sandbox", 0)) if "is_demo_sandbox" in cols else False
            r["agent_id"] = str(r.get("agent_id", "") or "") if "agent_id" in cols else ""
            r["market_regime"] = str(r.get("market_regime", "") or "") if "market_regime" in cols else ""
            r["classic_patterns"] = str(r.get("classic_patterns", "") or "") if "classic_patterns" in cols else ""
            r["in_trade_mfe_r"] = parse_num(r.get("in_trade_mfe_r")) if "in_trade_mfe_r" in cols else None
            r["in_trade_mae_r"] = parse_num(r.get("in_trade_mae_r")) if "in_trade_mae_r" in cols else None
            r["post_exit_mfe_r"] = parse_num(r.get("post_exit_mfe_r")) if "post_exit_mfe_r" in cols else None
            r["initial_stop_loss"] = str(r.get("initial_stop_loss", "") or "") if "initial_stop_loss" in cols else ""
            r["broker_account_id"] = str(r.get("broker_account_id", "") or "") if "broker_account_id" in cols else ""
            r["emotion_tags"] = str(r.get("emotion_tags", "") or "") if "emotion_tags" in cols else ""
            r["is_discipline_break"] = bool(r.get("is_discipline_break", 0)) if "is_discipline_break" in cols else False
        return rows
    finally:
        conn.close()


def summarize_metrics(rows: list[dict[str, Any]], sanitize_privacy: bool = False) -> dict[str, Any]:
    closed = [r for r in rows if r["outcome_bucket"] in ("win", "loss", "breakeven")]
    wins = [r for r in closed if r["outcome_bucket"] == "win"]
    losses = [r for r in closed if r["outcome_bucket"] == "loss"]
    r_vals = [r["realized_r"] for r in closed if r["realized_r"] is not None]
    win_rs = [r["realized_r"] for r in wins if r["realized_r"] is not None]
    loss_rs = [r["realized_r"] for r in losses if r["realized_r"] is not None]

    # Cumulative R drawdown
    cum_r = 0.0
    peak_r = 0.0
    max_dd_r = 0.0
    for rv in r_vals:
        cum_r += rv
        if cum_r > peak_r:
            peak_r = cum_r
        dd = peak_r - cum_r
        if dd > max_dd_r:
            max_dd_r = dd

    gross_win_r = sum(x for x in r_vals if x > 0)
    gross_loss_r = abs(sum(x for x in r_vals if x < 0))
    pf_r = round(gross_win_r / gross_loss_r, 2) if gross_loss_r > 0 else (round(gross_win_r, 2) if gross_win_r > 0 else None)

    mfe_vals = [r["in_trade_mfe_r"] for r in closed if r.get("in_trade_mfe_r") is not None]
    mae_vals = [r["in_trade_mae_r"] for r in closed if r.get("in_trade_mae_r") is not None]
    post_mfe_vals = [r["post_exit_mfe_r"] for r in closed if r.get("post_exit_mfe_r") is not None]

    r_coverage_pct = round(len(r_vals) * 100.0 / len(closed), 1) if closed else None
    out: dict[str, Any] = {
        "total_notes": len(rows),
        "closed_sample_count": len(closed),
        "r_sample_count": len(r_vals),
        "r_coverage_pct": r_coverage_pct,
        "wins": len(wins),
        "losses": len(losses),
        "win_rate_pct": round(len(wins) * 100.0 / len(closed), 1) if closed else None,
        "avg_win_r": round(sum(win_rs) / len(win_rs), 2) if win_rs else None,
        "avg_loss_r": round(sum(loss_rs) / len(loss_rs), 2) if loss_rs else None,
        "expectancy_r": round(sum(r_vals) / len(r_vals), 2) if r_vals else None,
        "net_r": round(sum(r_vals), 2) if r_vals else None,
        "profit_factor_r": pf_r,
        "max_drawdown_r": round(max_dd_r, 2) if r_vals else None,
        "avg_in_trade_mfe_r": round(sum(mfe_vals) / len(mfe_vals), 2) if mfe_vals else None,
        "avg_in_trade_mae_r": round(sum(mae_vals) / len(mae_vals), 2) if mae_vals else None,
        "avg_post_exit_mfe_r": round(sum(post_mfe_vals) / len(post_mfe_vals), 2) if post_mfe_vals else None,
        "small_sample_warning": len(closed) < 10,
        "low_sample_size_n30": 0 < len(closed) < 30,
    }
    if r_coverage_pct is not None and r_coverage_pct < 80.0:
        out["r_coverage_warning"] = (
            f"Only {len(r_vals)}/{len(closed)} ({r_coverage_pct}%) closed trades have valid initial StopLoss for R calculation; "
            "avg_r / profit_factor_r may be skewed by legacy breakeven orders missing initial_stop_loss."
        )
    if not sanitize_privacy:
        pnls = [parse_num(r.get("realized_pnl")) for r in closed]
        pnls = [p for p in pnls if p is not None]
        if pnls:
            out["net_pnl"] = round(sum(pnls), 2)
    return out


# ---------------------------------------------------------------------------
# Tool Implementations
# ---------------------------------------------------------------------------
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
    query = str(args.get("regime_query", "") or "").strip().lower()
    include_archived = bool(args.get("include_all_versions", True))

    items: list[dict[str, Any]] = []
    # Prefer direct read-only SQLite strategies table if available, fallback to strategies_snapshot.json
    conn = open_readonly_db(vault)
    if conn is not None:
        try:
            tables = {r[0].lower() for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
            if "strategies" in tables:
                items = [dict(r) for r in conn.execute("SELECT * FROM strategies ORDER BY name, version_number DESC").fetchall()]
        finally:
            conn.close()

    if not items:
        data = safe_read_json(vault / "strategies_snapshot.json")
        if isinstance(data, list):
            items = [x for x in data if isinstance(x, dict)]
        elif isinstance(data, dict):
            raw = data.get("strategies", data.get("items", []))
            if isinstance(raw, list):
                items = [x for x in raw if isinstance(x, dict)]

    if not items:
        return f"No strategies found in {vault}. Create a strategy inside Tredfolio or refresh snapshots."

    terms = [t for t in query.replace(",", " ").split() if t]
    matches = []
    for item in items:
        is_latest = item.get("is_latest", item.get("isLatest", 1))
        if not include_archived and not bool(is_latest):
            continue
        blob = json.dumps(item, ensure_ascii=False).lower()
        if not terms or any(t in blob for t in terms):
            matches.append(item)

    return json.dumps(
        {
            "vault": str(vault),
            "regime_query": query or "(all)",
            "matched_count": len(matches),
            "guidance": (
                "Reuse matching archived strategy baselines when a similar market regime returns. "
                "Verify sample_count and out-of-sample stability; historical statistics do not guarantee future results."
            ),
            "strategies": matches[:50],
        },
        ensure_ascii=False,
        indent=2,
    )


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


def tool_query_trades(vault: Path, args: dict[str, Any]) -> str:
    rows = fetch_local_notes(vault)
    symbol = str(args.get("symbol", "") or "").strip().lower()
    strategy = str(args.get("strategy_name", "") or "").strip().lower()
    version = str(args.get("strategy_version", "") or "").strip().lower()
    tag_or_regime = str(args.get("tag_or_regime", "") or "").strip().lower()
    agent_id = str(args.get("agent_id", "") or "").strip().lower()
    scope = str(args.get("scope", "all") or "all").strip().lower()  # live | demo | all
    outcome = str(args.get("outcome", "all") or "all").strip().lower()  # win | loss | all
    date_from = str(args.get("date_from", "") or "").strip()
    date_to = str(args.get("date_to", "") or "").strip()
    sanitize = bool(args.get("sanitize_privacy", False))
    limit = max(1, min(200, int(args.get("limit", 50))))

    filtered = []
    for r in rows:
        if symbol and symbol not in str(r.get("symbol", "")).lower():
            continue
        if strategy and strategy not in str(r.get("strategy_name", "")).lower():
            continue
        if version and version != str(r.get("strategy_version", "")).lower():
            continue
        if agent_id and agent_id != r["agent_id"].lower():
            continue
        if scope == "live" and r["is_demo_sandbox"]:
            continue
        if scope == "demo" and not r["is_demo_sandbox"]:
            continue
        if outcome in ("win", "loss") and r["outcome_bucket"] != outcome:
            continue
        jd = str(r.get("journal_date", "") or "")
        if date_from and jd and jd < date_from:
            continue
        if date_to and jd and jd > date_to:
            continue
        if tag_or_regime:
            hay = " ".join([
                str(r.get("tags", "")),
                r["market_regime"],
                r["classic_patterns"],
                str(r.get("memo", "")),
            ]).lower()
            if tag_or_regime not in hay:
                continue
        filtered.append(r)

    summary = summarize_metrics(filtered, sanitize_privacy=sanitize)
    out_trades = []
    for r in reversed(filtered[-limit:]):
        item: dict[str, Any] = {
            "id": r["id"],
            "journal_date": r.get("journal_date", ""),
            "symbol": r.get("symbol", ""),
            "timeframe": r.get("timeframe", ""),
            "direction": r.get("direction", ""),
            "direction_code": normalize_direction_code(str(r.get("direction", ""))),
            "status": r.get("status", ""),
            "outcome": r["outcome_bucket"],
            "realized_r": r["realized_r"],
            "in_trade_mfe_r": r["in_trade_mfe_r"],
            "in_trade_mae_r": r["in_trade_mae_r"],
            "post_exit_mfe_r": r["post_exit_mfe_r"],
            "pnl_points": r.get("pnl_points", ""),
            "spread_points": r.get("spread_points", ""),
            "strategy": f"{r.get('strategy_name', '')} {r.get('strategy_version', '')}".strip(),
            "market_regime": r["market_regime"],
            "classic_patterns": r["classic_patterns"],
            "tags": split_tags(str(r.get("tags", ""))),
            "emotion_tags": split_tags(str(r.get("emotion_tags", ""))),
            "is_discipline_break": bool(r.get("is_discipline_break", 0)),
            "indicators": r["indicators"],
            "is_demo_sandbox": r["is_demo_sandbox"],
            "agent_id": r["agent_id"],
            "entry_at": r.get("entry_at", ""),
            "exit_at": r.get("exit_at", ""),
            "decision_memo": r.get("memo", ""),
        }
        if not sanitize:
            item.update({
                "broker": r.get("broker", ""),
                "broker_account_id": r["broker_account_id"],
                "broker_ticket_id": r.get("broker_ticket_id", ""),
                "position_size": r.get("position_size", ""),
                "entry": r.get("entry", ""),
                "exit_price": r.get("exit_price", ""),
                "stop_loss": r.get("stop_loss", ""),
                "initial_stop_loss": r["initial_stop_loss"],
                "take_profit": r.get("take_profit", ""),
                "realized_pnl": r.get("realized_pnl", ""),
            })
        out_trades.append(item)

    return json.dumps(
        {
            "vault": str(vault),
            "privacy_sanitized": sanitize,
            "scope": scope,
            "summary": summary,
            "trades": out_trades,
        },
        ensure_ascii=False,
        indent=2,
    )


def tool_get_strategy_performance_breakdown(vault: Path, args: dict[str, Any]) -> str:
    rows = fetch_local_notes(vault)
    strat_filter = str(args.get("strategy_name", "") or "").strip().lower()
    scope = str(args.get("scope", "all") or "all").strip().lower()
    sanitize = bool(args.get("sanitize_privacy", False))

    filtered = []
    for r in rows:
        if scope == "live" and r["is_demo_sandbox"]:
            continue
        if scope == "demo" and not r["is_demo_sandbox"]:
            continue
        if strat_filter and strat_filter not in str(r.get("strategy_name", "")).lower():
            continue
        filtered.append(r)

    by_ver: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for r in filtered:
        sname = str(r.get("strategy_name") or "(Unassigned)").strip()
        sver = str(r.get("strategy_version") or "v1.0").strip()
        by_ver[f"{sname} · {sver}"].append(r)

    versions_out = []
    for key, grp in sorted(by_ver.items()):
        overall = summarize_metrics(grp, sanitize_privacy=sanitize)
        # Honest chronological 70% In-Sample vs 30% Out-of-Sample stability split
        closed = [x for x in grp if x["outcome_bucket"] in ("win", "loss", "breakeven")]
        split_info: dict[str, Any]
        if len(closed) >= 6:
            cut = max(1, int(round(len(closed) * 0.7)))
            split_info = {
                "in_sample_70pct": summarize_metrics(closed[:cut], sanitize_privacy=sanitize),
                "out_of_sample_30pct": summarize_metrics(closed[cut:], sanitize_privacy=sanitize),
            }
        else:
            split_info = {"note": "Need at least 6 closed trades for chronological 70/30 In-Sample vs Out-of-Sample split."}

        # Per-regime breakdown inside this strategy version
        reg_map: dict[str, list[dict[str, Any]]] = defaultdict(list)
        for x in grp:
            reg = x["market_regime"] or "(No Regime Tag)"
            reg_map[reg].append(x)

        # Black-Box Overfit Auditor verdict (objective N<20 / N<30 + OOS degradation check)
        audit_flags: list[str] = []
        if 0 < len(closed) < 20:
            audit_flags.append(f"LOW_SAMPLE_WARNING: closed_trades={len(closed)} (< 20); avoid tuning parameters on noise.")
        elif 20 <= len(closed) < 30:
            audit_flags.append(f"LOW_SAMPLE_SIZE: closed_trades={len(closed)} (< 30); treat parameter changes with caution.")
        if isinstance(split_info.get("in_sample_70pct"), dict) and isinstance(split_info.get("out_of_sample_30pct"), dict):
            is_exp = split_info["in_sample_70pct"].get("expectancy_r")
            oos_exp = split_info["out_of_sample_30pct"].get("expectancy_r")
            if is_exp is not None and oos_exp is not None and is_exp > 0 and oos_exp < 0:
                audit_flags.append(f"OOS_DEGRADATION_WARNING: in_sample_expectancy={is_exp}R vs out_of_sample={oos_exp}R.")

        versions_out.append({
            "strategy_version": key,
            "overall": overall,
            "chronological_split": split_info,
            "black_box_audit": {
                "low_sample_warning_n20": 0 < len(closed) < 20,
                "low_sample_size_n30": 0 < len(closed) < 30,
                "flags": audit_flags,
                "verdict": "PASS" if not audit_flags else "CAUTION_OVERFIT_RISK",
            },
            "by_market_regime": {rk: summarize_metrics(rv, sanitize_privacy=sanitize) for rk, rv in reg_map.items()},
        })

    return json.dumps(
        {
            "vault": str(vault),
            "scope": scope,
            "privacy_sanitized": sanitize,
            "total_strategies_versions": len(versions_out),
            "breakdown": versions_out,
            "compliance_note": "Historical record audit only. Past in-sample or out-of-sample performance does not guarantee future results.",
        },
        ensure_ascii=False,
        indent=2,
    )


def tool_get_habit_and_loss_audit(vault: Path, args: dict[str, Any]) -> str:
    rows = fetch_local_notes(vault)
    scope = str(args.get("scope", "all") or "all").strip().lower()
    sanitize = bool(args.get("sanitize_privacy", False))
    filtered = [
        r for r in rows
        if not (scope == "live" and r["is_demo_sandbox"]) and not (scope == "demo" and not r["is_demo_sandbox"])
    ]

    by_tag: dict[str, list[dict[str, Any]]] = defaultdict(list)
    by_emotion: dict[str, list[dict[str, Any]]] = defaultdict(list)
    by_sym: dict[str, list[dict[str, Any]]] = defaultdict(list)
    by_tf: dict[str, list[dict[str, Any]]] = defaultdict(list)
    by_agent: dict[str, list[dict[str, Any]]] = defaultdict(list)
    breaks: list[dict[str, Any]] = []
    compliant: list[dict[str, Any]] = []

    for r in filtered:
        for tg in split_tags(str(r.get("tags", ""))):
            by_tag[tg].append(r)
        for et in split_tags(str(r.get("emotion_tags", ""))):
            by_emotion[et].append(r)
        if bool(r.get("is_discipline_break", 0)):
            breaks.append(r)
        else:
            compliant.append(r)
        by_sym[str(r.get("symbol") or "(Unknown)")].append(r)
        by_tf[str(r.get("timeframe") or "(Unspecified)")].append(r)
        by_agent[r["agent_id"] or ("Demo Sandbox" if r["is_demo_sandbox"] else "Primary Live/Manual")].append(r)

    tag_stats = [{"tag": k, **summarize_metrics(v, sanitize_privacy=sanitize)} for k, v in by_tag.items()]
    tag_stats.sort(key=lambda x: (x["net_r"] if x["net_r"] is not None else 0.0))
    emotion_stats = [{"emotion": k, **summarize_metrics(v, sanitize_privacy=sanitize)} for k, v in by_emotion.items()]
    emotion_stats.sort(key=lambda x: (x["net_r"] if x["net_r"] is not None else 0.0))

    return json.dumps(
        {
            "vault": str(vault),
            "scope": scope,
            "privacy_sanitized": sanitize,
            "overall": summarize_metrics(filtered, sanitize_privacy=sanitize),
            "discipline_profile": {
                "total_trades": len(filtered),
                "discipline_break_count": len(breaks),
                "compliance_rate_pct": round(len(compliant) * 100.0 / len(filtered), 1) if filtered else None,
                "compliant_metrics": summarize_metrics(compliant, sanitize_privacy=sanitize),
                "discipline_break_metrics": summarize_metrics(breaks, sanitize_privacy=sanitize),
                "by_emotion_tag": emotion_stats[:15],
            },
            "most_costly_tags_first": tag_stats[:15],
            "best_performing_tags": list(reversed(tag_stats[-10:])) if tag_stats else [],
            "by_symbol": {k: summarize_metrics(v, sanitize_privacy=sanitize) for k, v in by_sym.items()},
            "by_timeframe": {k: summarize_metrics(v, sanitize_privacy=sanitize) for k, v in by_tf.items()},
            "by_agent_or_account": {k: summarize_metrics(v, sanitize_privacy=sanitize) for k, v in by_agent.items()},
        },
        ensure_ascii=False,
        indent=2,
    )


def _run_review_precommit_audit(payload: dict[str, Any]) -> tuple[list[str], list[str]]:
    missing: list[str] = []
    questions: list[str] = []
    reviews = payload.get("reviews")
    if isinstance(reviews, list) and reviews:
        thin = 0
        no_regime = 0
        no_discipline = 0
        no_next = 0
        for r in reviews:
            if not isinstance(r, dict):
                continue
            memo = str(r.get("memo", "") or "").strip()
            if len(memo) < 35:
                thin += 1
            if not str(r.get("marketRegime", "") or "").strip() and not any(
                k in memo.lower() for k in ("趋势", "震荡", "突破", "回调", "h4", "h1", "m30", "regime", "trend", "range")
            ):
                no_regime += 1
            if r.get("isDisciplineBreak") is None and not r.get("emotionTags") and not any(
                k in memo.lower() for k in ("纪律", "情绪", "心态", "冷静", "扛单", "追单", "discipline", "emotion")
            ):
                no_discipline += 1
            if not str(r.get("nextAction", "") or "").strip() and not any(
                k in memo.lower() for k in ("下一单", "改进", "下次", "反思", "next", "improve", "rule")
            ):
                no_next += 1
        if thin:
            missing.append(f"{thin} review(s) have a very brief memo (<35 chars).")
            questions.append("Did you include the complete entry rationale, multi-timeframe context, and in-trade MFE/MAE or stop-loss management?")
        if no_regime:
            missing.append(f"{no_regime} review(s) omit higher-timeframe marketRegime context.")
            questions.append("What higher-timeframe market regime (trend/range/news-volatility) framed each trade?")
        if no_discipline:
            missing.append(f"{no_discipline} review(s) omit explicit isDisciplineBreak / emotionTags assessment.")
            questions.append("Did you honestly evaluate isDisciplineBreak (true/false) and emotionTags for each trade?")
        if no_next:
            missing.append(f"{no_next} review(s) omit a concrete counterfactual reflection or nextAction.")
            questions.append("If replaying the trade, which objective cue warned early, and what exact nextAction should be checked before the next entry?")
    return missing, questions


def tool_submit_review_draft_to_inbox(vault: Path, args: dict[str, Any]) -> str:
    payload = args.get("payload")
    if not isinstance(payload, dict):
        return "Error: 'payload' must be a JSON object following TREDFOLIO_AI_SYNC_V2."
    agent_id = re.sub(r"[^a-zA-Z0-9_-]+", "_", str(args.get("agent_id", "agent") or "agent")).strip("_")[:24] or "agent"
    self_audit_confirmed = bool(args.get("self_audit_confirmed", False))
    self_audit_notes = str(args.get("self_audit_notes", "") or "").strip()

    missing, questions = _run_review_precommit_audit(payload)
    if missing and (not self_audit_confirmed or len(self_audit_notes) < 15):
        return json.dumps(
            {
                "status": "needs_self_audit",
                "missing_items": missing,
                "self_check_questions": questions,
                "black_box_notice": (
                    "Once committed, trade reviews are permanently frozen (append-only; AI cannot overwrite prior memos, "
                    "reassign strategy versions, erase discipline breaks, or flip Live/Demo flags). Please fix the omissions "
                    "OR resubmit with BOTH self_audit_confirmed=true AND substantive self_audit_notes (>= 15 chars) explaining your review."
                ),
            },
            ensure_ascii=False,
            indent=2,
        )

    inbox = vault / "ai_inbox"
    inbox.mkdir(parents=True, exist_ok=True)
    ts = time.strftime("%Y%m%d_%H%M%S")
    out_path = inbox / f"mcp_{agent_id}_{ts}_{os.getpid()}.json"

    envelope = {
        "protocol": payload.get("protocol", "TREDFOLIO_AI_SYNC_V2"),
        "source": "tredfolio-local-mcp",
        "agentId": agent_id,
        "selfAuditConfirmed": self_audit_confirmed,
        "selfAuditNotes": self_audit_notes,
        "created_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        **payload,
    }
    out_path.write_text(json.dumps(envelope, ensure_ascii=False, indent=2), encoding="utf-8")
    return json.dumps(
        {
            "status": "queued_for_human_preview",
            "agent_id": agent_id,
            "file": str(out_path),
            "note": (
                "Draft saved to local ai_inbox/ with concurrent agent-safe filename. "
                "Tredfolio Desktop enforces append-only Black-Box immutability (never overwrites broker facts, prior reviews, or discipline records)."
            ),
        },
        ensure_ascii=False,
        indent=2,
    )


def tool_submit_pattern_draft_to_inbox(vault: Path, args: dict[str, Any]) -> str:
    """U-11 Bidirectional AI Pattern Loop: queue an AI-mined normalized curve (e.g. 64 points) into local ai_inbox/."""
    name = str(args.get("name", "") or "").strip()
    curve = args.get("curve")
    if not name or not isinstance(curve, list) or len(curve) < 8:
        return "Error: 'name' (non-empty string) and 'curve' (array of >= 8 finite numbers) are required."
    clean_curve = [float(x) for x in curve if isinstance(x, (int, float))]
    if len(clean_curve) < 8:
        return "Error: 'curve' must contain at least 8 numeric points."

    agent_id = re.sub(r"[^a-zA-Z0-9_-]+", "_", str(args.get("source_agent", "agent") or "agent")).strip("_")[:24] or "agent"
    inbox = vault / "ai_inbox"
    inbox.mkdir(parents=True, exist_ok=True)
    ts = time.strftime("%Y%m%d_%H%M%S")
    out_path = inbox / f"mcp_pattern_{agent_id}_{ts}_{os.getpid()}.json"

    pattern_entry: dict[str, Any] = {
        "name": name,
        "timeframe": str(args.get("timeframe", "M15") or "M15").strip(),
        "polarity": str(args.get("polarity", "opportunity") or "opportunity").strip().lower(),
        "curve": clean_curve,
        "barCount": int(args.get("bar_count", 48) or 48),
        "sourceAgent": agent_id,
        "insightText": str(args.get("insight_text", "") or "").strip(),
        "memo": str(args.get("memo", "") or "").strip(),
    }
    if args.get("sample_count") is not None:
        pattern_entry["sampleCount"] = int(args["sample_count"])
    if args.get("win_rate_pct") is not None:
        pattern_entry["winRatePct"] = float(args["win_rate_pct"])
    if args.get("avg_r") is not None:
        pattern_entry["avgR"] = float(args["avg_r"])

    envelope = {
        "schemaVersion": "2.0",
        "protocol": "TREDFOLIO_AI_SYNC_V2",
        "source": "tredfolio-local-mcp",
        "agentId": agent_id,
        "created_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "customPatterns": [pattern_entry],
    }
    out_path.write_text(json.dumps(envelope, ensure_ascii=False, indent=2), encoding="utf-8")
    return json.dumps(
        {
            "status": "pattern_queued_for_studio_synthesis",
            "pattern_name": name,
            "polarity": pattern_entry["polarity"],
            "points": len(clean_curve),
            "file": str(out_path),
            "note": (
                "AI-mined bipolar pattern saved to ai_inbox/. Tredfolio Desktop will synthesize OHLC candlesticks in 0ms "
                "and add it to the local Custom Pattern Library (opportunity or avoidance slice) for 50,000-bar scanning."
            ),
        },
        ensure_ascii=False,
        indent=2,
    )


def tool_list_hypothesis_clusters(vault: Path, args: dict[str, Any]) -> str:
    """Read-only SQLite query returning open-schema multi-view hypothesis clusters and their big-sample status."""
    status_filter = str(args.get("status", "all") or "all").strip().lower()
    polarity_filter = str(args.get("polarity", "all") or "all").strip().lower()
    eligible_only = bool(args.get("eligible_only", False))

    conn = open_readonly_db(vault)
    if conn is None:
        return json.dumps({"count": 0, "hypotheses": [], "note": "Local notes.db not found yet."}, ensure_ascii=False, indent=2)
    try:
        tables = {str(r[0]).lower() for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
        if "hypothesis_clusters" not in tables:
            return json.dumps({"count": 0, "hypotheses": [], "note": "No hypothesis_clusters table yet (upgrade to Tredfolio v1.6.3+)."}, ensure_ascii=False, indent=2)

        rows = [dict(r) for r in conn.execute(
            "SELECT * FROM hypothesis_clusters ORDER BY ai_strategy_eligible DESC, total_sample_count DESC, id DESC"
        ).fetchall()]
        out_items = []
        for r in rows:
            st = str(r.get("lifecycle_status") or "early_hypothesis").lower()
            pol = str(r.get("polarity") or "profit").lower()
            elig = bool(r.get("ai_strategy_eligible", 0))
            if status_filter != "all" and st != status_filter:
                continue
            if polarity_filter != "all" and pol != polarity_filter:
                continue
            if eligible_only and not elig:
                continue
            try:
                views = json.loads(r.get("views_json") or "[]")
            except Exception:
                views = []
            out_items.append({
                "id": r.get("id"),
                "cluster_key": r.get("cluster_key"),
                "title": r.get("title"),
                "polarity": pol,
                "strategy_key": r.get("strategy_key"),
                "symbol": r.get("symbol"),
                "timeframe": r.get("timeframe"),
                "source_agent_id": r.get("source_agent_id"),
                "source_model_name": r.get("source_model_name") or r.get("source_agent_id") or "",
                "discovery_anchor_note_id": r.get("discovery_anchor_note_id", 0),
                "discovery_anchor_order_count": r.get("discovery_anchor_order_count", 0),
                "views": views,
                "baseline_sample_count": r.get("baseline_sample_count", 0),
                "oos_sample_count": r.get("oos_sample_count", 0),
                "live_oos_sample_count": r.get("live_oos_sample_count", 0),
                "live_oos_win_count": r.get("live_oos_win_count", 0),
                "demo_oos_sample_count": r.get("demo_oos_sample_count", 0),
                "demo_oos_win_count": r.get("demo_oos_win_count", 0),
                "passive_oos_sample_count": r.get("passive_oos_sample_count", 0),
                "passive_oos_win_count": r.get("passive_oos_win_count", 0),
                "active_oos_sample_count": r.get("active_oos_sample_count", 0),
                "active_oos_win_count": r.get("active_oos_win_count", 0),
                "weak_match_watch_count": r.get("weak_match_watch_count", 0),
                "avg_oos_match_score_pct": r.get("avg_oos_match_score_pct", 0.0),
                "total_sample_count": r.get("total_sample_count", 0),
                "win_count": r.get("win_count", 0),
                "loss_count": r.get("loss_count", 0),
                "baseline_win_rate_pct": r.get("baseline_win_rate_pct", 0.0),
                "oos_win_rate_pct": r.get("oos_win_rate_pct", 0.0),
                "win_rate_pct": r.get("win_rate_pct", 0.0),
                "avg_r": r.get("avg_r", 0.0),
                "control_win_rate_pct": r.get("control_win_rate_pct", 50.0),
                "edge_delta_pct": r.get("edge_delta_pct", 0.0),
                "oos_decay_pct": r.get("oos_decay_pct", 0.0),
                "has_win_rate_decay_warning": bool(r.get("has_win_rate_decay_warning", 0)),
                "ci_low_pct": r.get("ci_low_pct", 0.0),
                "ci_high_pct": r.get("ci_high_pct", 0.0),
                "z_score": r.get("z_score", 0.0),
                "confidence_pct": r.get("confidence_pct", 0.0),
                "verify_threshold": r.get("verify_threshold", 300),
                "verification_stages": {
                    "light": 30,
                    "medium": 100,
                    "deep": int(r.get("verify_threshold") or 300),
                },
                "lifecycle_status": st,
                "ai_strategy_eligible": elig,
                "is_recoverable": True,
                "last_evaluated_at": r.get("last_evaluated_at", ""),
            })
        # Also report live Prism readiness & live/virtual closed trade counts so any AI Agent immediately discovers Prism!
        local_notes = fetch_local_notes(vault)
        closed_notes = [n for n in local_notes if n.get("outcome_bucket") in ("win", "loss")]
        closed_demo = sum(1 for n in closed_notes if n.get("is_demo_sandbox"))
        closed_live = len(closed_notes) - closed_demo
        closed_total = len(closed_notes)
        return json.dumps(
            {
                "count": len(out_items),
                "prism_status": {
                    "byok_architecture": "User's own AI model performs open multi-view discovery; Tredfolio Desktop evaluates Walk-Forward OOS verification tiers independently.",
                    "closed_trades_total": closed_total,
                    "closed_live_trades": closed_live,
                    "closed_demo_trades": closed_demo,
                    "unlock_threshold": 100,
                    "prism_unlocked": closed_total >= 100,
                    "next_100_milestone": ((closed_total // 100) + 1) * 100,
                    "prism_blind_oos_only_path": str(vault / "prism_blind_oos_only.json"),
                    "prism_dataset_path": str(vault / "prism_scan_dataset.json"),
                    "ai_inbox_path": str(vault / "ai_inbox"),
                    "zero_hindsight_tip": "Stage A: read prism_blind_oos_only.json (zero outcomes; prefer ASCII directionCode) BEFORE prism_scan_dataset.json. Gold standard: set reviews[].preRegisteredPrisms while a trade is still open.",
                },
                "strategy_gate_rule": (
                    "Prism Walk-Forward Dual-Track Lifecycle: "
                    "(1) Zero in-sample green lights; only unseen post-anchor trades count as OOS; "
                    "(2) Virtual demo OOS is capped at demo_screened (hypothesis only); real live OOS progresses through Light (30) -> Medium (100) -> Deep (300-500); "
                    "(3) Warning/dormant statuses are stateless and never deleted — clusters automatically recover if future live OOS improves."
                ),
                "hypotheses": out_items,
            },
            ensure_ascii=False,
            indent=2,
        )
    finally:
        conn.close()


def tool_submit_hypothesis_draft_to_inbox(vault: Path, args: dict[str, Any]) -> str:
    """Queue an open-schema multi-view hypothesis cluster or append new matching OOS order IDs into ai_inbox/."""
    title = str(args.get("title", "") or "").strip()
    cluster_key = str(args.get("cluster_key", "") or "").strip()
    if not title and not cluster_key:
        return "Error: either 'title' or 'cluster_key' is required."

    agent_id = re.sub(r"[^a-zA-Z0-9_-]+", "_", str(args.get("source_agent_id", "agent") or "agent")).strip("_")[:24] or "agent"
    views = args.get("views") if isinstance(args.get("views"), list) else []
    base_ids = [int(x) for x in (args.get("baseline_order_ids") or []) if isinstance(x, (int, float)) and int(x) > 0]
    oos_ids = [int(x) for x in (args.get("oos_order_ids") or []) if isinstance(x, (int, float)) and int(x) > 0]
    raw_matches = args.get("oos_matches") if isinstance(args.get("oos_matches"), list) else []
    oos_matches = []
    for m in raw_matches:
        if not isinstance(m, dict):
            continue
        oid = m.get("orderId", m.get("order_id", m.get("id", 0)))
        try:
            oid_i = int(oid)
        except Exception:
            continue
        if oid_i <= 0:
            continue
        sc = m.get("matchScore", m.get("match_score", m.get("similarity", 85.0)))
        try:
            sc_f = float(sc)
        except Exception:
            sc_f = 85.0
        if 0.0 < sc_f <= 1.0:
            sc_f *= 100.0
        mode_s = str(m.get("mode", m.get("execution_mode", "passive")) or "passive").strip().lower()
        oos_matches.append({"orderId": oid_i, "matchScore": round(max(0.0, min(100.0, sc_f)), 1), "mode": "active" if mode_s == "active" else "passive"})
    source_model = str(args.get("source_model_name", "") or "").strip()
    self_audit_confirmed = bool(args.get("self_audit_confirmed", False))
    self_audit_notes = str(args.get("self_audit_notes", "") or "").strip()

    # Pre-Commit Self-Audit for brand-new Prism hypotheses (updating existing cluster with oos_ids/oos_matches skips this!)
    is_new_submission = len(base_ids) > 0 and len(oos_ids) == 0 and len(oos_matches) == 0
    if is_new_submission:
        h_missing: list[str] = []
        h_questions: list[str] = []
        if not source_model:
            h_missing.append("Missing explicit source_model_name (e.g. DeepSeek / Claude / ChatGPT).")
            h_questions.append("Please fill source_model_name with your exact model name for multi-AI attribution.")
        if len(base_ids) < 12:
            h_missing.append(f"Only {len(base_ids)} baseline_order_ids supplied (hard anti-overfitting minimum is >= 12).")
            h_questions.append("New Prism hypotheses require >= 12 genuinely matching baseline orders (and >= 100 closed account trades). Did you exclude unrelated noise trades?")
        if len(views) < 2:
            h_missing.append(f"Only {len(views)} dimension(s) listed in views.")
            h_questions.append("Did you check beyond a single angle (e.g., higher-TF structure, session/volatility, liquidity sweep, hold-time reaction, indicators, or post-loss psychology)? List all true dimensions (Dimension 1..N).")
        combined_text = " ".join(f"{v.get('viewName','')} {v.get('summary','')} {v.get('evidence','')}" for v in views if isinstance(v, dict)).lower()
        if not any(k in combined_text for k in ("失效", "反例", "例外", "不适用", "风险", "失败", "震荡", "点差", "滑点", "fail", "invalid", "counter", "risk", "regime")):
            h_missing.append("No counterexamples or failure regime boundary mentioned.")
            h_questions.append("Did you inspect failing counterexample trades and specify under which market regimes this hypothesis breaks down?")
        if h_missing and (not self_audit_confirmed or len(self_audit_notes) < 15):
            return json.dumps(
                {
                    "status": "needs_self_audit",
                    "missing_items": h_missing,
                    "self_check_questions": h_questions,
                    "black_box_notice": (
                        "Once born, a Prism hypothesis's title, polarity, original N dimensions, baselineOrderIds, and birth anchor "
                        "are PERMANENTLY FROZEN (append-only oosOrderIds thereafter). Please fix omissions OR resubmit with BOTH "
                        "self_audit_confirmed=true AND substantive self_audit_notes (>= 15 chars)."
                    ),
                },
                ensure_ascii=False,
                indent=2,
            )

    hyp_entry: dict[str, Any] = {
        "clusterKey": cluster_key,
        "title": title or cluster_key,
        "polarity": str(args.get("polarity", "profit") or "profit").strip().lower(),
        "strategyKey": str(args.get("strategy_key", "") or "").strip(),
        "symbol": str(args.get("symbol", "") or "").strip(),
        "timeframe": str(args.get("timeframe", "") or "").strip(),
        "sourceAgentId": agent_id,
        "sourceModelName": source_model or agent_id,
        "views": views,
        "baselineOrderIds": base_ids,
        "oosOrderIds": oos_ids,
        "oosMatches": oos_matches,
    }
    if args.get("verify_threshold") is not None:
        hyp_entry["verifyThreshold"] = int(args["verify_threshold"])

    inbox = vault / "ai_inbox"
    inbox.mkdir(parents=True, exist_ok=True)
    ts = time.strftime("%Y%m%d_%H%M%S")
    out_path = inbox / f"mcp_hyp_{agent_id}_{ts}_{os.getpid()}.json"
    envelope = {
        "schemaVersion": "2.0",
        "protocol": "TREDFOLIO_AI_SYNC_V2",
        "source": "tredfolio-local-mcp",
        "agentId": agent_id,
        "selfAuditConfirmed": self_audit_confirmed,
        "selfAuditNotes": self_audit_notes,
        "created_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "hypotheses": [hyp_entry],
    }
    out_path.write_text(json.dumps(envelope, ensure_ascii=False, indent=2), encoding="utf-8")
    return json.dumps(
        {
            "status": "hypothesis_queued_for_local_recomputation",
            "cluster_key": cluster_key or title,
            "views_count": len(views),
            "baseline_orders_count": len(base_ids),
            "oos_orders_count": len(oos_ids),
            "file": str(out_path),
            "note": (
                "Queued to ai_inbox/. Tredfolio Desktop enforces immutable birth definitions (append-only oosOrderIds), "
                "dual-lock anti-lookahead, positive-expectancy anti-Martingale guards, and Walk-Forward Dual-Track "
                "(Light >=30 / Medium >=100 / Deep >=300) recomputation directly from SQLite."
            ),
        },
        ensure_ascii=False,
        indent=2,
    )


READONLY_ANNOTATIONS = {
    "readOnlyHint": True,
    "destructiveHint": False,
    "idempotentHint": True,
    "openWorldHint": False,
}

INBOX_QUEUE_ANNOTATIONS = {
    "readOnlyHint": False,
    "destructiveHint": False,
    "idempotentHint": False,
    "openWorldHint": False,
}


TOOLS = [
    {
        "name": "get_trader_memory",
        "description": (
            "Read the trader's permanent local AI_TRADER_MEMORY.md file to restore cross-session context before any review or strategy session. "
            "Use this tool first when starting a new conversation; use query_trades or get_strategy_performance_breakdown instead when you need filtered trade rows or quantitative metrics. "
            "Returns Markdown text containing account overview, strategy version evolution (v1.0 -> v1.2), recurring emotional leaks, Prism hypothesis summary, and Black-Box integrity status. "
            "Side effects: strictly read-only. Returns an informative fallback message if AI_TRADER_MEMORY.md has not been generated yet."
        ),
        "annotations": {"title": "Read Permanent Local Trader Memory", **READONLY_ANNOTATIONS},
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
        "outputSchema": {
            "type": "object",
            "properties": {
                "markdown": {"type": "string", "description": "Full AI_TRADER_MEMORY.md Markdown capsule or initialization notice."},
            },
            "required": ["markdown"],
        },
    },
    {
        "name": "search_strategies_by_regime",
        "description": (
            "Search saved strategy definitions and versioned rule sets (v1.0 -> v1.2) in local strategies_snapshot.json by market regime, volatility profile, symbol, or indicator keyword. "
            "Use this tool to inspect strategy rules, entry/risk criteria, indicators, and linked Prisms; use get_strategy_performance_breakdown instead for statistical win-rate, expectancy R, and 70/30 OOS metrics. "
            "Returns JSON with keys: count (integer), query (string), and strategies (array of strategy objects with strategyKey, versionLabel, rules, indicators, and battleStats). "
            "Side effects: strictly read-only. Returns count=0 if no strategies match."
        ),
        "annotations": {"title": "Search Versioned Strategies by Market Regime", **READONLY_ANNOTATIONS},
        "inputSchema": {
            "type": "object",
            "properties": {
                "regime_query": {
                    "type": "string",
                    "description": "Case-insensitive substring matching market regime, symbol, strategy name, or indicator (e.g. 'XAUUSD', 'range', 'EMA200'). Omit or pass empty string to return all strategies.",
                },
                "include_all_versions": {
                    "type": "boolean",
                    "default": True,
                    "description": "Set true (default) to include frozen historical versions (v1.0, v1.1) alongside latest; set false to return only the latest version of each strategy.",
                },
            },
            "additionalProperties": False,
        },
        "outputSchema": {
            "type": "object",
            "properties": {
                "vault": {"type": "string"},
                "regime_query": {"type": "string"},
                "matched_count": {"type": "integer"},
                "guidance": {"type": "string"},
                "strategies": {"type": "array", "items": {"type": "object"}},
            },
            "required": ["matched_count", "strategies"],
        },
    },
    {
        "name": "list_pending_orders",
        "description": (
            "List the most recent broker-synced orders waiting for review from local pending_orders_snapshot.json. "
            "Use this tool specifically for quick inbox triage of recent unreviewed executions; use query_trades instead for custom filtering by symbol, date range, strategy, outcome, or privacy sanitization. "
            "Returns JSON with keys: totalRecentOrders, unreviewedOrderCount, and orders (array of recent trade snapshots with noteId, brokerTicketId, entry/exit, R-multiple, and MFE/MAE). "
            "Side effects: strictly read-only. Returns an empty orders array if pending_orders_snapshot.json does not exist yet."
        ),
        "annotations": {"title": "List Broker-Synced Pending Orders", **READONLY_ANNOTATIONS},
        "inputSchema": {
            "type": "object",
            "properties": {
                "limit": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 100,
                    "default": 25,
                    "description": "Maximum number of most recent pending orders to return (integer between 1 and 100, default 25).",
                }
            },
            "additionalProperties": False,
        },
        "outputSchema": {
            "type": "object",
            "properties": {
                "count": {"type": "integer"},
                "totalRecentOrders": {"type": "integer"},
                "unreviewedOrderCount": {"type": "integer"},
                "orders": {"type": "array", "items": {"type": "object"}},
            },
            "required": ["orders"],
        },
    },
    {
        "name": "query_trades",
        "description": (
            "Query individual local trade records directly from notes.db in strict SQLite read-only mode (mode=ro) with flexible filters. "
            "Use this tool to inspect specific trade rows, memos, indicators, and MFE/MAE; use get_strategy_performance_breakdown for aggregated strategy stats or list_pending_orders for quick recent-order triage. "
            "Returns JSON with keys: vault, privacy_sanitized, scope, summary (aggregate win/loss/expectancy metrics), and trades (array of matching trade objects). "
            "Side effects: strictly read-only; purchased commercial packs are always excluded. Returns an empty trades array if notes.db is absent or no rows match."
        ),
        "annotations": {"title": "Query Local Trade Ledger (Read-Only SQLite)", **READONLY_ANNOTATIONS},
        "inputSchema": {
            "type": "object",
            "properties": {
                "symbol": {"type": "string", "description": "Case-insensitive instrument substring filter (e.g. 'XAUUSD', 'EURUSD', 'NQ')."},
                "strategy_name": {"type": "string", "description": "Case-insensitive strategy name substring filter."},
                "strategy_version": {"type": "string", "description": "Exact strategy version label filter (e.g. 'v1.0', 'v1.2')."},
                "tag_or_regime": {"type": "string", "description": "Case-insensitive substring matching tags, classicPatterns, or marketRegime."},
                "agent_id": {"type": "string", "description": "Multi-agent sandbox identifier filter (e.g. 'Agent1')."},
                "scope": {"type": "string", "enum": ["all", "live", "demo"], "default": "all", "description": "Ledger track filter: 'all' (default), 'live' real account only, or 'demo' virtual AI sandbox only."},
                "outcome": {"type": "string", "enum": ["all", "win", "loss"], "default": "all", "description": "Outcome bucket filter: 'all' (default), 'win', or 'loss'."},
                "date_from": {"type": "string", "description": "Inclusive start date in YYYY-MM-DD format (e.g. '2026-12-01')."},
                "date_to": {"type": "string", "description": "Inclusive end date in YYYY-MM-DD format (e.g. '2026-12-31')."},
                "sanitize_privacy": {"type": "boolean", "default": False, "description": "Set true to redact dollar PnL, lot sizes, broker names, and ticket IDs while preserving R-multiples and reasoning."},
                "limit": {"type": "integer", "minimum": 1, "maximum": 200, "default": 50, "description": "Maximum number of trade rows returned (integer 1-200, default 50)."},
            },
            "additionalProperties": False,
        },
        "outputSchema": {
            "type": "object",
            "properties": {
                "vault": {"type": "string"},
                "privacy_sanitized": {"type": "boolean"},
                "scope": {"type": "string"},
                "summary": {"type": "object"},
                "trades": {"type": "array", "items": {"type": "object"}},
            },
            "required": ["summary", "trades"],
        },
    },
    {
        "name": "get_strategy_performance_breakdown",
        "description": (
            "Compute aggregated quantitative performance metrics grouped by strategy version (v1.0 vs v1.1) and market regime directly from read-only SQLite. "
            "Use this tool to compare strategy versions, check 70/30 In-Sample vs Out-of-Sample stability, and inspect low-sample overfit warnings; use get_habit_and_loss_audit instead to rank emotional/tag leaks, or search_strategies_by_regime to read strategy rule text. "
            "Returns JSON with keys: vault, scope, privacy_sanitized, total_strategies_versions, breakdown (per-version overall metrics, chronological_split, black_box_audit verdict, and by_market_regime), and compliance_note. "
            "Side effects: strictly read-only."
        ),
        "annotations": {"title": "Analyze Strategy Version & OOS Performance", **READONLY_ANNOTATIONS},
        "inputSchema": {
            "type": "object",
            "properties": {
                "strategy_name": {"type": "string", "description": "Optional case-insensitive strategy name substring filter; omit to analyze all strategies."},
                "scope": {"type": "string", "enum": ["all", "live", "demo"], "default": "all", "description": "Ledger track filter: 'all' (default), 'live', or 'demo'."},
                "sanitize_privacy": {"type": "boolean", "default": False, "description": "Set true to omit dollar PnL totals and return pure R-multiple metrics."},
            },
            "additionalProperties": False,
        },
        "outputSchema": {
            "type": "object",
            "properties": {
                "vault": {"type": "string"},
                "scope": {"type": "string"},
                "privacy_sanitized": {"type": "boolean"},
                "total_strategies_versions": {"type": "integer"},
                "breakdown": {"type": "array", "items": {"type": "object"}},
                "compliance_note": {"type": "string"},
            },
            "required": ["total_strategies_versions", "breakdown"],
        },
    },
    {
        "name": "get_habit_and_loss_audit",
        "description": (
            "Audit behavioral discipline, recurring emotional leaks, and tag/symbol/timeframe expectancy directly from read-only SQLite. "
            "Use this tool to find behavioral mistakes (FOMO, revenge trading, early exits) and compare compliant vs discipline-break trades; use get_strategy_performance_breakdown instead for versioned strategy rule performance. "
            "Returns JSON with keys: vault, scope, privacy_sanitized, overall, discipline_profile (compliance_rate_pct, compliant_metrics, discipline_break_metrics, by_emotion_tag), most_costly_tags_first, best_performing_tags, by_symbol, by_timeframe, and by_agent_or_account. "
            "Side effects: strictly read-only."
        ),
        "annotations": {"title": "Audit Recurring Habits & Discipline Leaks", **READONLY_ANNOTATIONS},
        "inputSchema": {
            "type": "object",
            "properties": {
                "scope": {"type": "string", "enum": ["all", "live", "demo"], "default": "all", "description": "Ledger track filter: 'all' (default), 'live', or 'demo'."},
                "sanitize_privacy": {"type": "boolean", "default": False, "description": "Set true to redact dollar totals and report pure R metrics."},
            },
            "additionalProperties": False,
        },
        "outputSchema": {
            "type": "object",
            "properties": {
                "vault": {"type": "string"},
                "scope": {"type": "string"},
                "privacy_sanitized": {"type": "boolean"},
                "overall": {"type": "object"},
                "discipline_profile": {"type": "object"},
                "most_costly_tags_first": {"type": "array", "items": {"type": "object"}},
                "best_performing_tags": {"type": "array", "items": {"type": "object"}},
                "by_symbol": {"type": "object"},
                "by_timeframe": {"type": "object"},
                "by_agent_or_account": {"type": "object"},
            },
            "required": ["overall", "discipline_profile"],
        },
    },
    {
        "name": "list_hypothesis_clusters",
        "description": (
            "Read all Prism Plan open-schema N-dimensional profit/loss hypothesis clusters and readiness status from local read-only SQLite. "
            "Use this tool to inspect existing Prisms, birth anchors, Live vs Virtual OOS progress, Wilson 95% CI, Z-score, decay warnings, and the path to physically isolated prism_blind_oos_only.json before proposing or updating hypotheses via submit_hypothesis_draft_to_inbox. "
            "Returns JSON with keys: count, prism_status (closed trade counts, unlock status, blind OOS file path, dataset path, inbox path), strategy_gate_rule, and hypotheses (array of cluster objects). "
            "Side effects: strictly read-only; dormant clusters are preserved and never deleted."
        ),
        "annotations": {"title": "List Prism N-Dimensional Hypothesis Pool (Walk-Forward Dual-Track)", **READONLY_ANNOTATIONS},
        "inputSchema": {
            "type": "object",
            "properties": {
                "status": {
                    "type": "string",
                    "enum": ["all", "candidate_observing", "demo_screened", "light_verified", "medium_verified", "deep_verified", "overfit_warning", "dormant_invalidated"],
                    "default": "all",
                    "description": "Filter by Prism 7-state Walk-Forward lifecycle status (default 'all').",
                },
                "polarity": {
                    "type": "string",
                    "enum": ["all", "profit", "loss", "neutral"],
                    "default": "all",
                    "description": "Filter by cluster polarity: 'all' (default), 'profit' (opportunity), 'loss' (avoidance minefield), or 'neutral'.",
                },
                "eligible_only": {
                    "type": "boolean",
                    "default": False,
                    "description": "Set true to return only clusters that passed Real Live OOS verification (Light >=30 / Medium >=100 / Deep >=300 with positive expectancy) and are eligible for strategy rules.",
                },
            },
            "additionalProperties": False,
        },
        "outputSchema": {
            "type": "object",
            "properties": {
                "count": {"type": "integer"},
                "prism_status": {"type": "object"},
                "strategy_gate_rule": {"type": "string"},
                "hypotheses": {"type": "array", "items": {"type": "object"}},
            },
            "required": ["count", "hypotheses"],
        },
    },
    {
        "name": "submit_review_draft_to_inbox",
        "description": (
            "Queue a TREDFOLIO_AI_SYNC_V2 trade review, open-trade Prism pre-registration (preRegisteredPrisms), or strategy version upgrade JSON draft into local ai_inbox/. "
            "Use this tool for trade reviews and strategy updates; use submit_pattern_draft_to_inbox for K-line curves or submit_hypothesis_draft_to_inbox for Prism hypothesis clusters. "
            "Returns JSON with status='queued_for_human_preview' and saved file path, OR status='needs_self_audit' with missing_items and self_check_questions if blind spots exist and substantive self_audit_notes (>=15 chars) were not supplied. "
            "Side effects: creates one timestamped JSON file in ai_inbox/ (never writes SQLite directly, never alters broker prices/PnL, never executes trades)."
        ),
        "annotations": {"title": "Queue Trade Review or Strategy Draft to Inbox", **INBOX_QUEUE_ANNOTATIONS},
        "inputSchema": {
            "type": "object",
            "properties": {
                "payload": {"type": "object", "description": "JSON object conforming to TREDFOLIO_AI_SYNC_V2 schema (strategies, reviews with optional preRegisteredPrisms while open, customPatterns, hypotheses)."},
                "agent_id": {"type": "string", "description": "Optional agent identifier for concurrent multi-agent filename isolation (alphanumeric/dash/underscore, max 24 chars, e.g. 'Agent1')."},
                "self_audit_confirmed": {"type": "boolean", "default": False, "description": "Set true after completing the pre-commit 6-point self-audit checklist (if omissions exist, must ALSO supply self_audit_notes >= 15 chars)."},
                "self_audit_notes": {"type": "string", "description": "Substantive self-audit confirmation note (>= 15 chars) addressing checklist blind spots when overriding audit warnings."},
            },
            "required": ["payload"],
            "additionalProperties": False,
        },
        "outputSchema": {
            "type": "object",
            "properties": {
                "status": {"type": "string", "enum": ["queued_for_human_preview", "needs_self_audit"]},
                "agent_id": {"type": "string"},
                "file": {"type": "string"},
                "missing_items": {"type": "array", "items": {"type": "string"}},
                "self_check_questions": {"type": "array", "items": {"type": "string"}},
                "note": {"type": "string"},
            },
            "required": ["status"],
        },
    },
    {
        "name": "submit_pattern_draft_to_inbox",
        "description": (
            "Queue an AI-mined normalized K-line shape curve (minimum 8 numeric points, typically 64) into local ai_inbox/ as a green Opportunity slice or red Avoidance slice for the Custom Pattern Library. "
            "Use this tool specifically for visual K-line geometry curves; use submit_hypothesis_draft_to_inbox for multi-dimensional statistical rules or submit_review_draft_to_inbox for trade notes. "
            "Returns JSON with status='pattern_queued_for_studio_synthesis', pattern_name, polarity, points, and saved file path (or an error string if curve has <8 valid numbers). "
            "Side effects: creates one JSON draft file in ai_inbox/ for local OHLC candlestick synthesis inside Tredfolio Desktop."
        ),
        "annotations": {"title": "Queue Bipolar K-Line Pattern Slice Draft", **INBOX_QUEUE_ANNOTATIONS},
        "inputSchema": {
            "type": "object",
            "properties": {
                "name": {"type": "string", "description": "Pattern slice name (e.g. 'Gold Asian Sweep Reversal' or 'False Breakout Trap')."},
                "timeframe": {"type": "string", "default": "M15", "description": "Reference timeframe (e.g. 'M5', 'M15', 'H1'; default 'M15')."},
                "polarity": {"type": "string", "enum": ["opportunity", "avoidance"], "default": "opportunity", "description": "'opportunity' (default) for winning setup slice or 'avoidance' for losing minefield slice."},
                "curve": {"type": "array", "items": {"type": "number"}, "description": "Normalized price curve array (>= 8 finite numbers, typically 64)."},
                "bar_count": {"type": "integer", "default": 48, "description": "Synthesized OHLC bar count (20-88, default 48)."},
                "source_agent": {"type": "string", "default": "agent", "description": "Originating agent identifier (e.g. 'Agent1')."},
                "sample_count": {"type": "integer", "description": "Optional supporting trade sample count."},
                "win_rate_pct": {"type": "number", "description": "Optional empirical win rate percentage (0-100)."},
                "avg_r": {"type": "number", "description": "Optional average realized R-multiple."},
                "insight_text": {"type": "string", "description": "Concise structural summary of the candlestick slice."},
                "memo": {"type": "string", "description": "Additional regime conditions or statistical notes."},
            },
            "required": ["name", "curve"],
            "additionalProperties": False,
        },
        "outputSchema": {
            "type": "object",
            "properties": {
                "status": {"type": "string"},
                "pattern_name": {"type": "string"},
                "polarity": {"type": "string"},
                "points": {"type": "integer"},
                "file": {"type": "string"},
                "note": {"type": "string"},
            },
            "required": ["status", "file"],
        },
    },
    {
        "name": "submit_hypothesis_draft_to_inbox",
        "description": (
            "Queue a Prism Plan open-schema N-dimensional profit/loss hypothesis cluster (or append post-anchor blind OOS order IDs to an existing cluster) into local ai_inbox/. "
            "Use this tool for Prism hypotheses after reading list_hypothesis_clusters and prism_blind_oos_only.json; use submit_review_draft_to_inbox for individual trade reviews or submit_pattern_draft_to_inbox for K-line curves. "
            "Brand-new hypotheses require >=100 closed vault trades and >=12 baseline_order_ids; Real Live OOS requires broker-receipt trades. "
            "Returns JSON with status='hypothesis_queued_for_local_recomputation' and saved file path, OR status='needs_self_audit' if new-cluster omissions exist without substantive self_audit_notes (>=15 chars). "
            "Side effects: creates one JSON draft file in ai_inbox/ (birth definitions are permanently frozen once imported by Tredfolio Desktop)."
        ),
        "annotations": {"title": "Queue Multi-View Hypothesis or OOS Observation", **INBOX_QUEUE_ANNOTATIONS},
        "inputSchema": {
            "type": "object",
            "properties": {
                "cluster_key": {"type": "string", "description": "Stable unique key for creating or updating an existing hypothesis (e.g. 'xau_high_vol_sweep')."},
                "title": {"type": "string", "description": "Human-readable hypothesis title describing the recurring profit edge or loss minefield."},
                "polarity": {"type": "string", "enum": ["profit", "loss", "neutral"], "default": "profit", "description": "'profit' (default), 'loss' avoidance cluster, or 'neutral' observation."},
                "strategy_key": {"type": "string", "description": "Optional related strategyKey."},
                "symbol": {"type": "string", "description": "Optional primary instrument (e.g. 'XAUUSD')."},
                "timeframe": {"type": "string", "description": "Optional primary timeframe (e.g. 'M15')."},
                "source_agent_id": {"type": "string", "default": "agent", "description": "Originating agent ID (e.g. 'Agent1')."},
                "views": {
                    "type": "array",
                    "description": "Arbitrary open-schema dimensions invented by AI (unlimited Dimension 1..N, zero rigid category cap).",
                    "items": {
                        "type": "object",
                        "properties": {
                            "viewName": {"type": "string", "description": "Free-form dimension title (e.g. 'Dimension 1 · Candle Compression', 'Dimension 2 · Liquidity Sweep Rhythm')."},
                            "summary": {"type": "string", "description": "Plain-language observation from this specific angle."},
                            "evidence": {"type": "string", "description": "Concrete supporting cues observed across the referenced orders."},
                            "linkedPatternName": {"type": "string", "description": "Optional Custom Pattern Library name if a 2D K-line slice is attached."},
                        },
                    },
                },
                "baseline_order_ids": {"type": "array", "items": {"type": "integer"}, "description": "Local SQLite note IDs or brokerTicketIds supporting the initial hypothesis (minimum 12 for brand-new clusters)."},
                "oos_order_ids": {"type": "array", "items": {"type": "integer"}, "description": "Post-anchor blind OOS note IDs or brokerTicketIds matched after hypothesis birth (additive only)."},
                "oos_matches": {
                    "type": "array",
                    "description": "Preferred scored blind OOS matches with >=80% objective fidelity gate (60-79% filtered as weak-watch only; <60% ignored) and passive vs active execution attribution.",
                    "items": {
                        "type": "object",
                        "properties": {
                            "orderId": {"type": "integer", "description": "Post-anchor SQLite noteId or brokerTicketId."},
                            "matchScore": {"type": "number", "minimum": 0, "maximum": 100, "description": "Objective match fidelity 0-100 (>=80 counts as official OOS; 60-79 weak-watch only; <60 ignored)."},
                            "mode": {"type": "string", "enum": ["passive", "active"], "default": "passive", "description": "'passive' (hit naturally under prior strategy) or 'active' (intentionally executed via linked strategy / pre-registration)."},
                        },
                        "required": ["orderId", "matchScore"],
                    },
                },
                "source_model_name": {"type": "string", "description": "Discovering AI model name (e.g. 'DeepSeek-R1', 'Claude-Sonnet', 'Doubao') stamped permanently for multi-AI attribution."},
                "verify_threshold": {"type": "integer", "minimum": 300, "maximum": 500, "default": 300, "description": "Deep live verification OOS threshold (integer 300-500, default 300)."},
                "self_audit_confirmed": {"type": "boolean", "default": False, "description": "Set true after completing the pre-commit 6-point self-audit (if omissions exist, must ALSO supply self_audit_notes >= 15 chars)."},
                "self_audit_notes": {"type": "string", "description": "Substantive self-audit confirmation note (>= 15 chars) explaining why any flagged omissions are intentional."},
            },
            "required": ["title"],
            "additionalProperties": False,
        },
        "outputSchema": {
            "type": "object",
            "properties": {
                "status": {"type": "string", "enum": ["hypothesis_queued_for_local_recomputation", "needs_self_audit"]},
                "cluster_key": {"type": "string"},
                "views_count": {"type": "integer"},
                "baseline_orders_count": {"type": "integer"},
                "oos_orders_count": {"type": "integer"},
                "file": {"type": "string"},
                "missing_items": {"type": "array", "items": {"type": "string"}},
                "self_check_questions": {"type": "array", "items": {"type": "string"}},
                "note": {"type": "string"},
            },
            "required": ["status"],
        },
    },
]

TOOL_HANDLERS = {
    "get_trader_memory": tool_get_trader_memory,
    "search_strategies_by_regime": tool_search_strategies_by_regime,
    "list_pending_orders": tool_list_pending_orders,
    "query_trades": tool_query_trades,
    "get_strategy_performance_breakdown": tool_get_strategy_performance_breakdown,
    "get_habit_and_loss_audit": tool_get_habit_and_loss_audit,
    "list_hypothesis_clusters": tool_list_hypothesis_clusters,
    "submit_review_draft_to_inbox": tool_submit_review_draft_to_inbox,
    "submit_pattern_draft_to_inbox": tool_submit_pattern_draft_to_inbox,
    "submit_hypothesis_draft_to_inbox": tool_submit_hypothesis_draft_to_inbox,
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
            return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Unknown tool: {name}"}}
        try:
            text = handler(vault, arguments)
            return {"jsonrpc": "2.0", "id": req_id, "result": {"content": [{"type": "text", "text": text}], "isError": False}}
        except Exception as exc:
            return {"jsonrpc": "2.0", "id": req_id, "result": {"content": [{"type": "text", "text": f"Error: {exc}"}], "isError": True}}
    if req_id is None:
        return None
    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Method not found: {method}"}}


def run_cli(args: argparse.Namespace) -> None:
    vault = resolve_vault_dir(args.vault)
    cmd = args.cli
    if cmd == "memory":
        print(tool_get_trader_memory(vault, {}))
    elif cmd == "search-regime":
        print(tool_search_strategies_by_regime(vault, {"regime_query": args.query or ""}))
    elif cmd == "pending":
        print(tool_list_pending_orders(vault, {"limit": args.limit}))
    elif cmd == "query-trades":
        print(tool_query_trades(vault, {
            "symbol": args.symbol or "",
            "strategy_name": args.strategy or "",
            "strategy_version": args.version or "",
            "tag_or_regime": args.query or "",
            "agent_id": args.agent or "",
            "scope": args.scope,
            "outcome": args.outcome,
            "date_from": args.date_from or "",
            "date_to": args.date_to or "",
            "sanitize_privacy": args.sanitize,
            "limit": args.limit,
        }))
    elif cmd == "strategy-breakdown":
        print(tool_get_strategy_performance_breakdown(vault, {
            "strategy_name": args.strategy or "",
            "scope": args.scope,
            "sanitize_privacy": args.sanitize,
        }))
    elif cmd == "habit-audit":
        print(tool_get_habit_and_loss_audit(vault, {
            "scope": args.scope,
            "sanitize_privacy": args.sanitize,
        }))
    elif cmd == "hypotheses":
        print(tool_list_hypothesis_clusters(vault, {"status": "all", "polarity": "all"}))
    else:
        raise SystemExit(f"Unknown --cli command: {cmd}")


def main() -> None:
    if len(sys.argv) > 1 and ("--cli" in sys.argv or "-h" in sys.argv or "--help" in sys.argv):
        p = argparse.ArgumentParser(description="Tredfolio Local MCP Server & Read-Only Research CLI v2.3")
        p.add_argument("--cli", choices=["memory", "search-regime", "pending", "query-trades", "strategy-breakdown", "habit-audit", "hypotheses"])
        p.add_argument("--vault", default="", help="Override Tredfolio vault folder")
        p.add_argument("--symbol", default="")
        p.add_argument("--strategy", default="")
        p.add_argument("--version", default="")
        p.add_argument("--query", default="", help="Regime/tag search text")
        p.add_argument("--agent", default="", help="Filter by Multi-Agent ID")
        p.add_argument("--scope", choices=["all", "live", "demo"], default="all")
        p.add_argument("--outcome", choices=["all", "win", "loss"], default="all")
        p.add_argument("--date-from", dest="date_from", default="")
        p.add_argument("--date-to", dest="date_to", default="")
        p.add_argument("--sanitize", action="store_true", help="Strip dollar amounts, lots, broker & tickets")
        p.add_argument("--limit", type=int, default=50)
        ns = p.parse_args()
        if ns.cli:
            run_cli(ns)
            return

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
