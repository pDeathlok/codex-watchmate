#!/usr/bin/env python3
"""Read-only MCP server exposing local Codex usage and task status."""

from __future__ import annotations

import json
import os
import re
import sqlite3
import sys
import argparse
from contextlib import closing
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


CODEX_HOME = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex"))
STATE_DB_CANDIDATES = (
    CODEX_HOME / "state_5.sqlite",
    CODEX_HOME / "sqlite" / "state_5.sqlite",
)
API_BILLING_URL = "https://platform.openai.com/settings/organization/billing/overview"
API_BALANCE_DB = Path.home() / "Library" / "Application Support" / "CodexWatchmate" / "api-balance" / "history.sqlite3"
API_BALANCE_HISTORY_LIMIT = 30


@dataclass(frozen=True)
class UsageWindow:
    name: str
    window_minutes: int
    used_percent: float
    remaining_percent: float
    resets_at: int | None
    resets_at_local: str | None


def _local_time(timestamp: int | None) -> str | None:
    if timestamp is None:
        return None
    return datetime.fromtimestamp(timestamp, tz=timezone.utc).astimezone().isoformat(timespec="minutes")


def read_api_balance() -> dict[str, Any]:
    snapshot: dict[str, Any] = {
        "available": False,
        "source": "manual_billing_overview",
        "billing_url": API_BILLING_URL,
        "currency": "USD",
        "history": [],
    }
    try:
        if API_BALANCE_DB.is_file():
            database_uri = API_BALANCE_DB.as_uri() + "?mode=ro"
            with closing(sqlite3.connect(database_uri, uri=True)) as connection:
                rows = connection.execute(
                    "SELECT amount_cents, recorded_at FROM balances ORDER BY id DESC LIMIT ?",
                    (API_BALANCE_HISTORY_LIMIT,),
                ).fetchall()
            if rows:
                snapshot.update(
                    available=True,
                    history=[{"amount_cents": amount, "recorded_at": date} for amount, date in rows],
                    change_cents=rows[0][0] - rows[1][0] if len(rows) > 1 else None,
                )
                return snapshot
    except (OSError, sqlite3.Error):
        snapshot["reason"] = "无法读取本地 API 余额记录。"
        return snapshot
    snapshot["reason"] = "尚未记录 API 余额。请在 Watchmate 菜单栏打开账单页并录入金额。"
    return snapshot


def record_api_balance(value: str) -> dict[str, Any]:
    cleaned = value.strip().replace("−", "-")
    match = re.fullmatch(
        r"(?P<minus>-?)(?:US\$|\$)?"
        r"(?P<amount>(?:[0-9]{1,3}(?:,[0-9]{3}){1,2}|[0-9]{1,9})(?:\.[0-9]{1,2})?)",
        cleaned,
    )
    if len(value) > 128 or match is None:
        raise ValueError("请输入账单页显示的美元金额，例如 12.34 或 -0.50。")
    dollars, _, cents = match["amount"].replace(",", "").partition(".")
    amount_cents = (int(dollars) * 100 + int(cents.ljust(2, "0"))) * (-1 if match["minus"] else 1)

    API_BALANCE_DB.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with closing(sqlite3.connect(API_BALANCE_DB)) as connection, connection:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS balances (id INTEGER PRIMARY KEY, amount_cents INTEGER NOT NULL, recorded_at TEXT NOT NULL)"
        )
        connection.execute(
            "INSERT INTO balances (amount_cents, recorded_at) VALUES (?, ?)",
            (amount_cents, datetime.now(timezone.utc).isoformat(timespec="seconds")),
        )
        connection.execute(
            "DELETE FROM balances WHERE id NOT IN (SELECT id FROM balances ORDER BY id DESC LIMIT ?)",
            (API_BALANCE_HISTORY_LIMIT,),
        )
    return read_api_balance()


def _read_json_lines(path: Path) -> list[dict[str, Any]]:
    records: list[dict[str, Any]] = []
    try:
        with path.open("r", encoding="utf-8", errors="replace") as handle:
            for raw_line in handle:
                try:
                    value = json.loads(raw_line)
                except json.JSONDecodeError:
                    continue
                if isinstance(value, dict):
                    records.append(value)
    except OSError:
        return []
    return records


def _recent_rollouts(limit: int = 30) -> list[Path]:
    candidates: list[Path] = []
    for folder_name in ("sessions", "archived_sessions"):
        folder = CODEX_HOME / folder_name
        if folder.exists():
            candidates.extend(folder.rglob("*.jsonl"))
    try:
        return sorted(candidates, key=lambda item: item.stat().st_mtime, reverse=True)[:limit]
    except OSError:
        return candidates[:limit]


def read_usage() -> dict[str, Any]:
    """Return the newest general Codex limit without mixing model-specific buckets."""
    snapshots: dict[str, tuple[str, dict[str, Any], str, dict[str, Any] | None]] = {}
    for path in _recent_rollouts():
        for record in _read_json_lines(path):
            payload = record.get("payload")
            if not isinstance(payload, dict) or payload.get("type") != "token_count":
                continue
            limits = payload.get("rate_limits")
            timestamp = record.get("timestamp")
            if not isinstance(limits, dict) or not isinstance(timestamp, str):
                continue
            limit_id = str(limits.get("limit_id") or "unknown")
            existing = snapshots.get(limit_id)
            if existing is None or timestamp > existing[0]:
                token_info = payload.get("info") if isinstance(payload.get("info"), dict) else None
                snapshots[limit_id] = (timestamp, limits, str(path), token_info)

    if not snapshots:
        return {"available": False, "reason": "未在本机会话日志中找到用量快照。"}

    selected_id = "codex" if "codex" in snapshots else max(snapshots, key=lambda key: snapshots[key][0])
    observed_at, limits, source, token_info = snapshots[selected_id]
    windows: list[UsageWindow] = []
    for key in ("primary", "secondary"):
        value = limits.get(key)
        if not isinstance(value, dict):
            continue
        used = float(value.get("used_percent", 0.0))
        minutes = int(value.get("window_minutes", 0))
        label = {300: "5 小时窗口", 10080: "7 天窗口"}.get(minutes, f"{minutes} 分钟窗口")
        reset = value.get("resets_at")
        reset_int = int(reset) if isinstance(reset, (int, float)) else None
        windows.append(
            UsageWindow(
                name=label,
                window_minutes=minutes,
                used_percent=used,
                remaining_percent=max(0.0, 100.0 - used),
                resets_at=reset_int,
                resets_at_local=_local_time(reset_int),
            )
        )

    return {
        "available": True,
        "observed_at": observed_at,
        "limit_id": selected_id,
        "limit_name": limits.get("limit_name") or "Codex 通用额度",
        "plan_type": limits.get("plan_type"),
        "rate_limit_reached_type": limits.get("rate_limit_reached_type"),
        "windows": [asdict(window) for window in windows],
        "current_thread_tokens": (token_info or {}).get("total_token_usage"),
        "source": source,
        "other_limits": [
            {
                "limit_id": limit_id,
                "limit_name": snapshot[1].get("limit_name") or limit_id,
                "observed_at": snapshot[0],
                "windows": _limit_windows(snapshot[1]),
            }
            for limit_id, snapshot in sorted(snapshots.items())
            if limit_id != selected_id
        ],
    }


def _limit_windows(limits: dict[str, Any]) -> list[dict[str, Any]]:
    windows: list[dict[str, Any]] = []
    for key in ("primary", "secondary"):
        value = limits.get(key)
        if not isinstance(value, dict):
            continue
        used = float(value.get("used_percent", 0.0))
        minutes = int(value.get("window_minutes", 0))
        reset = value.get("resets_at")
        reset_int = int(reset) if isinstance(reset, (int, float)) else None
        windows.append(
            asdict(
                UsageWindow(
                    name={300: "5 小时窗口", 10080: "7 天窗口"}.get(minutes, f"{minutes} 分钟窗口"),
                    window_minutes=minutes,
                    used_percent=used,
                    remaining_percent=max(0.0, 100.0 - used),
                    resets_at=reset_int,
                    resets_at_local=_local_time(reset_int),
                )
            )
        )
    return windows


def _state_db() -> Path | None:
    return next((path for path in STATE_DB_CANDIDATES if path.exists()), None)


def _rollout_state(path: Path, updated_at: int) -> tuple[str, str | None]:
    last_event_at: datetime | None = None
    last_complete_at: datetime | None = None
    last_error: str | None = None
    for record in _read_json_lines(path):
        raw_timestamp = record.get("timestamp")
        try:
            timestamp = datetime.fromisoformat(str(raw_timestamp).replace("Z", "+00:00"))
        except ValueError:
            continue
        last_event_at = max(last_event_at, timestamp) if last_event_at else timestamp
        payload = record.get("payload")
        if not isinstance(payload, dict):
            continue
        event_type = payload.get("type")
        if event_type == "task_complete":
            last_complete_at = timestamp
        elif event_type in {"turn_aborted", "error"}:
            last_error = str(payload.get("message") or event_type)

    now = datetime.now(timezone.utc)
    fallback = datetime.fromtimestamp(updated_at, tz=timezone.utc)
    event_at = last_event_at or fallback
    seconds_idle = max(0.0, (now - event_at).total_seconds())
    incomplete = last_complete_at is None or event_at > last_complete_at
    if last_error and incomplete:
        return "failed", last_error
    if incomplete and seconds_idle >= 300:
        return "possibly_stuck", f"当前轮次约 {int(seconds_idle // 60)} 分钟没有新事件"
    if incomplete:
        return "running", None
    return "completed", None


def read_tasks(limit: int = 12) -> dict[str, Any]:
    """Return recent thread estimates plus native batch job states."""
    db_path = _state_db()
    if db_path is None:
        return {"available": False, "reason": "未找到 Codex 本地状态库。"}
    threads: list[dict[str, Any]] = []
    jobs: list[dict[str, Any]] = []
    try:
        connection = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
        connection.row_factory = sqlite3.Row
        rows = connection.execute(
            """
            SELECT id, title, cwd, rollout_path, updated_at, tokens_used, archived
            FROM threads
            WHERE archived = 0 AND preview <> ''
            ORDER BY updated_at DESC
            LIMIT ?
            """,
            (max(1, min(limit, 50)),),
        ).fetchall()
        for row in rows:
            title = str(row["title"] or "")
            # Approval-review and other internal threads can use an entire prompt as a title.
            # Excluding them prevents accidental conversation-content disclosure.
            if len(title) > 160 or "TRANSCRIPT START" in title or "APPROVAL REQUEST" in title:
                continue
            rollout = Path(row["rollout_path"])
            status, note = _rollout_state(rollout, int(row["updated_at"]))
            threads.append(
                {
                    "id": row["id"],
                    "title": title,
                    "cwd": row["cwd"],
                    "status": status,
                    "note": note,
                    "updated_at": _local_time(int(row["updated_at"])),
                    "tokens_used": int(row["tokens_used"]),
                    "estimated": True,
                }
            )
        try:
            job_rows = connection.execute(
                """
                SELECT id, name, status, updated_at, completed_at, last_error
                FROM agent_jobs
                ORDER BY updated_at DESC
                LIMIT ?
                """,
                (max(1, min(limit, 50)),),
            ).fetchall()
            jobs = [
                {
                    "id": row["id"],
                    "name": row["name"],
                    "status": row["status"],
                    "updated_at": _local_time(int(row["updated_at"])),
                    "completed_at": _local_time(row["completed_at"]),
                    "last_error": row["last_error"],
                    "estimated": False,
                }
                for row in job_rows
            ]
        except sqlite3.OperationalError:
            jobs = []
        connection.close()
    except (OSError, sqlite3.Error) as exc:
        return {"available": False, "reason": f"读取本地状态库失败：{exc}"}
    return {"available": True, "threads": threads, "batch_jobs": jobs, "source": str(db_path)}


def build_dashboard(limit: int = 8) -> dict[str, Any]:
    usage = read_usage()
    tasks = read_tasks(limit)
    alerts: list[dict[str, str]] = []
    for window in usage.get("windows", []):
        if float(window.get("remaining_percent", 100)) <= 20:
            alerts.append({"level": "high", "message": f"{window['name']}用量仅剩 {window['remaining_percent']:.0f}%"})
    for thread in tasks.get("threads", []):
        if thread.get("status") == "possibly_stuck":
            alerts.append({"level": "medium", "message": f"任务可能卡住：{thread['title']}"})
        elif thread.get("status") == "failed":
            alerts.append({"level": "high", "message": f"任务失败：{thread['title']}"})
    for job in tasks.get("batch_jobs", []):
        if str(job.get("status", "")).lower() in {"failed", "error"} or job.get("last_error"):
            alerts.append({"level": "high", "message": f"批处理失败：{job['name']}"})
    return {
        "generated_at": datetime.now().astimezone().isoformat(timespec="seconds"),
        "summary": "需要关注" if alerts else "运行正常",
        "alerts": alerts,
        "usage": usage,
        "api_balance": read_api_balance(),
        "tasks": tasks,
        "privacy": "读取本机用量事件、任务元数据及手动录入的 API 余额，不返回提示词、会话正文或认证信息。",
    }


TOOLS: list[dict[str, Any]] = [
    {
        "name": "codex_watchmate_dashboard",
        "description": "查看 Codex 剩余用量、手动记录的 OpenAI API 预付余额、近期任务与风险提醒。",
        "inputSchema": {"type": "object", "properties": {"limit": {"type": "integer", "minimum": 1, "maximum": 20}}, "additionalProperties": False},
    },
    {
        "name": "codex_watchmate_usage",
        "description": "读取本机最新 Codex 用量窗口、剩余百分比和重置时间。",
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    },
    {
        "name": "codex_watchmate_api_balance",
        "description": "读取手动记录的 OpenAI API 预付余额（USD）、记录时间、余额变化和近期历史。",
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    },
    {
        "name": "codex_watchmate_tasks",
        "description": "读取近期任务、疑似执行中或卡住状态，以及批处理失败信息。",
        "inputSchema": {"type": "object", "properties": {"limit": {"type": "integer", "minimum": 1, "maximum": 50}}, "additionalProperties": False},
    },
]


def _tool_result(payload: dict[str, Any]) -> dict[str, Any]:
    return {
        "content": [{"type": "text", "text": json.dumps(payload, ensure_ascii=False, indent=2)}],
        "structuredContent": payload,
    }


def handle_request(request: dict[str, Any]) -> dict[str, Any] | None:
    method = request.get("method")
    request_id = request.get("id")
    if request_id is None:
        return None
    if method == "initialize":
        result = {
            "protocolVersion": "2024-11-05",
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "codex-watchmate", "version": "0.1.0"},
        }
    elif method == "tools/list":
        result = {"tools": TOOLS}
    elif method == "tools/call":
        params = request.get("params") if isinstance(request.get("params"), dict) else {}
        arguments = params.get("arguments") if isinstance(params.get("arguments"), dict) else {}
        name = params.get("name")
        limit = int(arguments.get("limit", 8))
        if name == "codex_watchmate_dashboard":
            result = _tool_result(build_dashboard(limit))
        elif name == "codex_watchmate_usage":
            result = _tool_result(read_usage())
        elif name == "codex_watchmate_api_balance":
            result = _tool_result(read_api_balance())
        elif name == "codex_watchmate_tasks":
            result = _tool_result(read_tasks(limit))
        else:
            return {"jsonrpc": "2.0", "id": request_id, "error": {"code": -32601, "message": f"Unknown tool: {name}"}}
    elif method == "ping":
        result = {}
    else:
        return {"jsonrpc": "2.0", "id": request_id, "error": {"code": -32601, "message": f"Method not found: {method}"}}
    return {"jsonrpc": "2.0", "id": request_id, "result": result}


def main() -> None:
    parser = argparse.ArgumentParser(add_help=False)
    operation = parser.add_mutually_exclusive_group()
    operation.add_argument("--snapshot", action="store_true")
    operation.add_argument("--record-api-balance", action="store_true")
    parser.add_argument("--limit", type=int, default=8)
    args, _ = parser.parse_known_args()
    if args.snapshot:
        print(json.dumps(build_dashboard(max(1, min(args.limit, 20))), ensure_ascii=False))
        return
    if args.record_api_balance:
        try:
            snapshot = record_api_balance(sys.stdin.read(129))
        except ValueError as exc:
            sys.exit(str(exc))
        except (OSError, sqlite3.Error):
            sys.exit("无法保存本地 API 余额记录。")
        print(json.dumps(snapshot, ensure_ascii=False))
        return
    for raw_line in sys.stdin:
        try:
            request = json.loads(raw_line)
            if not isinstance(request, dict):
                continue
            response = handle_request(request)
            if response is not None:
                sys.stdout.write(json.dumps(response, ensure_ascii=False) + "\n")
                sys.stdout.flush()
        except Exception as exc:  # Keep the MCP process alive after malformed calls.
            error = {"jsonrpc": "2.0", "id": None, "error": {"code": -32603, "message": str(exc)}}
            sys.stdout.write(json.dumps(error, ensure_ascii=False) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    main()
