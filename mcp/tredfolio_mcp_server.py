#!/usr/bin/env python3
"""
Tredfolio Local MCP Server & Read-Only Research CLI (v2.2.0)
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
SERVER_VERSION = "2.2.0"

NUM_RE = re.compile(r"[-+]?\d+(?:\.\d+)?")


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
    text = path.read_text(encoding="utf-8", errors="replace")
    return text if len(text) <= max_chars else text[:max_chars] + "\n\n...[truncated for context budget]"


def safe_read_json(path: Path) -> Any:
    if not path.exists():
        return None
    try:
        return json.loads(path.read_text(encoding="utf-8", errors="replace"))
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
    by_sym: dict[str, list[dict[str, Any]]] = defaultdict(list)
    by_tf: dict[str, list[dict[str, Any]]] = defaultdict(list)
    by_agent: dict[str, list[dict[str, Any]]] = defaultdict(list)

    for r in filtered:
        for tg in split_tags(str(r.get("tags", ""))):
            by_tag[tg].append(r)
        by_sym[str(r.get("symbol") or "(Unknown)")].append(r)
        by_tf[str(r.get("timeframe") or "(Unspecified)")].append(r)
        by_agent[r["agent_id"] or ("Demo Sandbox" if r["is_demo_sandbox"] else "Primary Live/Manual")].append(r)

    tag_stats = [{"tag": k, **summarize_metrics(v, sanitize_privacy=sanitize)} for k, v in by_tag.items()]
    tag_stats.sort(key=lambda x: (x["net_r"] if x["net_r"] is not None else 0.0))

    return json.dumps(
        {
            "vault": str(vault),
            "scope": scope,
            "privacy_sanitized": sanitize,
            "overall": summarize_metrics(filtered, sanitize_privacy=sanitize),
            "most_costly_tags_first": tag_stats[:15],
            "best_performing_tags": list(reversed(tag_stats[-10:])) if tag_stats else [],
            "by_symbol": {k: summarize_metrics(v, sanitize_privacy=sanitize) for k, v in by_sym.items()},
            "by_timeframe": {k: summarize_metrics(v, sanitize_privacy=sanitize) for k, v in by_tf.items()},
            "by_agent_or_account": {k: summarize_metrics(v, sanitize_privacy=sanitize) for k, v in by_agent.items()},
        },
        ensure_ascii=False,
        indent=2,
    )


def tool_submit_review_draft_to_inbox(vault: Path, args: dict[str, Any]) -> str:
    payload = args.get("payload")
    if not isinstance(payload, dict):
        return "Error: 'payload' must be a JSON object following TREDFOLIO_AI_SYNC_V2."
    agent_id = re.sub(r"[^a-zA-Z0-9_-]+", "_", str(args.get("agent_id", "agent") or "agent")).strip("_")[:24] or "agent"

    inbox = vault / "ai_inbox"
    inbox.mkdir(parents=True, exist_ok=True)
    ts = time.strftime("%Y%m%d_%H%M%S")
    out_path = inbox / f"mcp_{agent_id}_{ts}_{os.getpid()}.json"

    envelope = {
        "protocol": payload.get("protocol", "TREDFOLIO_AI_SYNC_V2"),
        "source": "tredfolio-local-mcp",
        "agentId": agent_id,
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
                "Tredfolio Desktop will preview or auto-archive it without ever altering read-only broker prices/PnL."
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
            "points": len(clean_curve),
            "file": str(out_path),
            "note": (
                "AI-mined pattern saved to ai_inbox/. Tredfolio Desktop will synthesize OHLC candlesticks in 0ms "
                "and add it to the local Custom Pattern Library for 50,000-bar scanning & human review."
            ),
        },
        ensure_ascii=False,
        indent=2,
    )


TOOLS = [
    {
        "name": "get_trader_memory",
        "description": "Read the trader's permanent local AI_TRADER_MEMORY.md file to eliminate cross-session AI amnesia.",
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    },
    {
        "name": "search_strategies_by_regime",
        "description": (
            "Search versioned strategies (v1.0 -> v1.1 -> v1.2) by market regime tag, volatility cycle, "
            "symbol, or indicator to reuse a proven baseline when a market regime returns."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "regime_query": {"type": "string", "description": "Regime label, symbol, or indicator keyword."},
                "include_all_versions": {"type": "boolean", "default": True},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "list_pending_orders",
        "description": "List read-only broker-synced orders awaiting structured review from pending_orders_snapshot.json.",
        "inputSchema": {
            "type": "object",
            "properties": {"limit": {"type": "integer", "minimum": 1, "maximum": 100, "default": 25}},
            "additionalProperties": False,
        },
    },
    {
        "name": "query_trades",
        "description": (
            "Directly query local notes.db in strict SQLite read-only mode (mode=ro) by symbol, date range, "
            "strategy/version, regime/tag, agent_id, live/demo scope, or outcome. Supports sanitize_privacy=true "
            "to hide real dollar PnL, lot sizes, broker names, and ticket IDs while exposing pure R-multiples and reasoning."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "symbol": {"type": "string"},
                "strategy_name": {"type": "string"},
                "strategy_version": {"type": "string"},
                "tag_or_regime": {"type": "string"},
                "agent_id": {"type": "string"},
                "scope": {"type": "string", "enum": ["all", "live", "demo"], "default": "all"},
                "outcome": {"type": "string", "enum": ["all", "win", "loss"], "default": "all"},
                "date_from": {"type": "string", "description": "YYYY-MM-DD"},
                "date_to": {"type": "string", "description": "YYYY-MM-DD"},
                "sanitize_privacy": {"type": "boolean", "default": False},
                "limit": {"type": "integer", "minimum": 1, "maximum": 200, "default": 50},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "get_strategy_performance_breakdown",
        "description": (
            "Compute objective read-only performance metrics per strategy version (v1.0 vs v1.1) and per market regime: "
            "sample count, win rate, profit factor, avg win/loss R, expectancy R, max drawdown R, and chronological "
            "70% In-Sample vs 30% Out-of-Sample stability split."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "strategy_name": {"type": "string"},
                "scope": {"type": "string", "enum": ["all", "live", "demo"], "default": "all"},
                "sanitize_privacy": {"type": "boolean", "default": False},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "get_habit_and_loss_audit",
        "description": (
            "Audit recurring emotional/execution tags, symbols, timeframes, and multi-agent demo accounts directly "
            "from read-only notes.db to surface the most expensive recurring habits and strongest edge pockets."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "scope": {"type": "string", "enum": ["all", "live", "demo"], "default": "all"},
                "sanitize_privacy": {"type": "boolean", "default": False},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "submit_review_draft_to_inbox",
        "description": (
            "Drop a concurrent-safe TREDFOLIO_AI_SYNC_V2 trade review or strategy-upgrade JSON draft into local ai_inbox/ "
            "for human preview inside Tredfolio (never writes SQLite directly; never executes trades)."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "payload": {"type": "object"},
                "agent_id": {"type": "string", "description": "Optional agent tag for multi-agent parallel isolation."},
            },
            "required": ["payload"],
            "additionalProperties": False,
        },
    },
    {
        "name": "submit_pattern_draft_to_inbox",
        "description": (
            "Submit an AI-mined high-win-rate normalized K-line curve (e.g. 64 points) into local ai_inbox/ so "
            "Tredfolio Desktop synthesizes realistic OHLC candlesticks in 0ms and saves it to the Custom Pattern Library."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "name": {"type": "string", "description": "Pattern name (e.g. Gold Asian Sweep Reversal)."},
                "timeframe": {"type": "string", "default": "M15"},
                "curve": {"type": "array", "items": {"type": "number"}, "description": "Normalized curve array (>= 8 points, typically 64)."},
                "bar_count": {"type": "integer", "default": 48},
                "source_agent": {"type": "string", "default": "agent"},
                "sample_count": {"type": "integer"},
                "win_rate_pct": {"type": "number"},
                "avg_r": {"type": "number"},
                "insight_text": {"type": "string"},
                "memo": {"type": "string"},
            },
            "required": ["name", "curve"],
            "additionalProperties": False,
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
    "submit_review_draft_to_inbox": tool_submit_review_draft_to_inbox,
    "submit_pattern_draft_to_inbox": tool_submit_pattern_draft_to_inbox,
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
    else:
        raise SystemExit(f"Unknown --cli command: {cmd}")


def main() -> None:
    if len(sys.argv) > 1 and ("--cli" in sys.argv or "-h" in sys.argv or "--help" in sys.argv):
        p = argparse.ArgumentParser(description="Tredfolio Local MCP Server & Read-Only Research CLI v2.0")
        p.add_argument("--cli", choices=["memory", "search-regime", "pending", "query-trades", "strategy-breakdown", "habit-audit"])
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
