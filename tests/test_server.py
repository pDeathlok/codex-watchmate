from __future__ import annotations

import importlib.util
import sys
import tempfile
import unittest
import json
from pathlib import Path
from unittest.mock import patch


SERVER_PATH = Path(__file__).parents[1] / "scripts" / "server.py"
SPEC = importlib.util.spec_from_file_location("codex_watchmate_server", SERVER_PATH)
assert SPEC is not None and SPEC.loader is not None
server = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = server
SPEC.loader.exec_module(server)


class ServerTests(unittest.TestCase):
    def test_unknown_tool_returns_json_rpc_error(self) -> None:
        response = server.handle_request(
            {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "missing", "arguments": {}}}
        )
        self.assertEqual(response["error"]["code"], -32601)

    def test_completed_rollout_is_detected(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "rollout.jsonl"
            path.write_text(
                '{"timestamp":"2026-07-17T02:00:00Z","payload":{"type":"task_complete"}}\n',
                encoding="utf-8",
            )
            status, note = server._rollout_state(path, 1784253600)
            self.assertEqual(status, "completed")
            self.assertIsNone(note)

    def test_initialize_lists_server_info(self) -> None:
        response = server.handle_request({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}})
        self.assertEqual(response["result"]["serverInfo"]["name"], "codex-watchmate")

    def test_api_balance_tool_reports_missing_balance_without_creating_storage(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            database = Path(folder) / "api-balance" / "history.sqlite3"
            with patch.object(server, "API_BALANCE_DB", database):
                response = server.handle_request({
                    "jsonrpc": "2.0",
                    "id": 1,
                    "method": "tools/call",
                    "params": {"name": "codex_watchmate_api_balance"},
                })
            balance = response["result"]["structuredContent"]
            self.assertFalse(balance["available"])
            self.assertEqual(balance["history"], [])
            self.assertEqual(balance["billing_url"], server.API_BILLING_URL)
            self.assertFalse(database.parent.exists())

    def test_api_balance_retains_rechecks_and_preserves_signed_cents(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            database = Path(folder) / "api-balance" / "history.sqlite3"
            with patch.object(server, "API_BALANCE_DB", database), patch.object(server, "API_BALANCE_HISTORY_LIMIT", 2):
                first = server.record_api_balance("$1,234.56")
                self.assertEqual(first["history"][0]["amount_cents"], 123456)
                self.assertIsNone(first["change_cents"])
                server.record_api_balance("0")
                latest = server.record_api_balance("−$0.07")
                with self.assertRaises(ValueError):
                    server.record_api_balance("$1,23.45")
                self.assertEqual(server.read_api_balance(), latest)
            self.assertTrue(latest["available"])
            self.assertEqual(latest["source"], "manual_billing_overview")
            self.assertEqual([item["amount_cents"] for item in latest["history"]], [-7, 0])
            self.assertEqual(latest["change_cents"], -7)
            self.assertTrue(latest["history"][0]["recorded_at"].endswith("+00:00"))

    def test_general_limit_wins_over_newer_model_specific_limit(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            sessions = root / "sessions"
            sessions.mkdir()
            rollout = sessions / "rollout.jsonl"
            records = [
                {
                    "timestamp": "2026-07-17T06:25:00Z",
                    "payload": {
                        "type": "token_count",
                        "rate_limits": {
                            "limit_id": "codex",
                            "primary": {"used_percent": 7, "window_minutes": 10080, "resets_at": 1784782944},
                        },
                    },
                },
                {
                    "timestamp": "2026-07-17T07:08:00Z",
                    "payload": {
                        "type": "token_count",
                        "rate_limits": {
                            "limit_id": "codex_bengalfox",
                            "limit_name": "GPT-5.3-Codex-Spark",
                            "primary": {"used_percent": 0, "window_minutes": 10080, "resets_at": 1784876912},
                        },
                    },
                },
            ]
            rollout.write_text("".join(json.dumps(item) + "\n" for item in records), encoding="utf-8")
            previous = server.CODEX_HOME
            server.CODEX_HOME = root
            try:
                usage = server.read_usage()
            finally:
                server.CODEX_HOME = previous
            self.assertEqual(usage["limit_id"], "codex")
            self.assertEqual(usage["windows"][0]["remaining_percent"], 93)
            self.assertEqual(usage["other_limits"][0]["limit_id"], "codex_bengalfox")


if __name__ == "__main__":
    unittest.main()
