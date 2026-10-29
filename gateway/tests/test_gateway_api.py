"""Gateway tests: auth enforcement, error envelopes, schema contract, WS streaming.

Stdlib `unittest` so the suite runs without extra installs:
    /home/dali/.hermes/hermes-agent/venv/bin/python -m unittest discover -s gateway/tests -v

Transport/auth/contract are what this gateway owns; the real Hermes bridge is exercised
separately in test_hermes_bridge_integration.py.
"""

from __future__ import annotations

import importlib
import os
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

TOKEN = "test-token-abc123"


def _fresh_app(monkeypatch_token: str | None = TOKEN):
    """Reimport gateway.main with the given token so module-level state is clean."""
    if monkeypatch_token is None:
        os.environ.pop("HERMES_GATEWAY_TOKEN", None)
    else:
        os.environ["HERMES_GATEWAY_TOKEN"] = monkeypatch_token
    for module in [m for m in list(sys.modules) if m.startswith("gateway")]:
        del sys.modules[module]
    return importlib.import_module("gateway.main")


class GatewayTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self.gateway = _fresh_app()
        # Stub the bridge: no real Hermes process during transport tests.
        async def fake_run_turn(prompt: str, session_id: str):
            return f"echo: {prompt}", []

        self.gateway.bridge.run_turn = fake_run_turn
        self.gateway.bridge.available = lambda: True
        from fastapi.testclient import TestClient

        self.client = TestClient(self.gateway.app)
        self.client.__enter__()

    def tearDown(self) -> None:
        self.client.__exit__(None, None, None)

    @property
    def auth(self) -> dict[str, str]:
        return {"Authorization": f"Bearer {TOKEN}"}

    # -- health -------------------------------------------------------------

    def test_health_is_public(self) -> None:
        response = self.client.get("/api/v1/health")
        self.assertEqual(response.status_code, 200)
        body = response.json()
        self.assertEqual(body["status"], "ok")
        self.assertEqual(body["api_version"], "1")
        self.assertTrue(body["hermes_available"])

    # -- auth ---------------------------------------------------------------

    def test_chat_requires_token(self) -> None:
        response = self.client.post("/api/v1/chat", json={"message": "hello"})
        self.assertEqual(response.status_code, 401)
        self.assertEqual(response.json()["status"], "error")

    def test_chat_rejects_wrong_token(self) -> None:
        response = self.client.post(
            "/api/v1/chat",
            json={"message": "hello"},
            headers={"Authorization": "Bearer wrong-token"},
        )
        self.assertEqual(response.status_code, 401)

    # -- contract -----------------------------------------------------------

    def test_chat_returns_versioned_schema(self) -> None:
        response = self.client.post(
            "/api/v1/chat",
            json={"message": "status please", "session_id": "test-session"},
            headers=self.auth,
        )
        self.assertEqual(response.status_code, 200)
        body = response.json()
        for field in (
            "request_id",
            "session_id",
            "message_id",
            "timestamp",
            "message_type",
            "content",
            "status",
        ):
            self.assertIn(field, body, f"missing contract field: {field}")
        self.assertEqual(body["status"], "ok")
        self.assertEqual(body["content"], "echo: status please")
        self.assertEqual(body["session_id"], "test-session")

    def test_chat_rejects_empty_message(self) -> None:
        response = self.client.post(
            "/api/v1/chat", json={"message": ""}, headers=self.auth
        )
        self.assertEqual(response.status_code, 422)

    def test_chat_rejects_oversized_message(self) -> None:
        response = self.client.post(
            "/api/v1/chat", json={"message": "x" * 9000}, headers=self.auth
        )
        self.assertEqual(response.status_code, 422)

    def test_capabilities_requires_token(self) -> None:
        self.assertEqual(self.client.get("/api/v1/capabilities").status_code, 401)
        response = self.client.get("/api/v1/capabilities", headers=self.auth)
        self.assertEqual(response.status_code, 200)
        body = response.json()
        self.assertTrue(body["features"]["chat"])
        self.assertGreater(body["limits"]["max_message_chars"], 0)

    def test_hermes_failure_returns_error_envelope(self) -> None:
        """A failing agent turn surfaces an explicit error, never a fabricated success."""
        async def failing(prompt: str, session_id: str):
            raise RuntimeError("hermes_timeout")

        self.gateway.bridge.run_turn = failing
        response = self.client.post(
            "/api/v1/chat", json={"message": "hello"}, headers=self.auth
        )
        self.assertEqual(response.status_code, 502)
        body = response.json()
        self.assertEqual(body["status"], "error")
        self.assertEqual(body["error_code"], "hermes_timeout")

    # -- websocket ----------------------------------------------------------

    def test_websocket_rejects_bad_token(self) -> None:
        from starlette.websockets import WebSocketDisconnect

        with self.assertRaises(WebSocketDisconnect):
            with self.client.websocket_connect("/api/v1/events?token=nope") as ws:
                ws.receive_json()

    def test_websocket_streams_status_and_final(self) -> None:
        with self.client.websocket_connect(f"/api/v1/events?token={TOKEN}") as ws:
            ws.send_json({"message": "hi", "session_id": "ws-session"})
            first = ws.receive_json()
            self.assertEqual(first["type"], "status")
            self.assertEqual(first["status"], "thinking")

            frames = []
            while True:
                frame = ws.receive_json()
                frames.append(frame)
                if frame["type"] == "final":
                    break
            self.assertEqual(frames[-1]["content"], "echo: hi")
            self.assertTrue(any(f["type"] == "delta" for f in frames))


class FailClosedTestCase(unittest.TestCase):
    def test_missing_token_configuration_refuses_requests(self) -> None:
        """Without HERMES_GATEWAY_TOKEN the gateway must refuse, not serve openly."""
        gateway = _fresh_app(monkeypatch_token=None)
        from fastapi.testclient import TestClient

        with TestClient(gateway.app) as client:
            response = client.post(
                "/api/v1/chat",
                json={"message": "hello"},
                headers={"Authorization": "Bearer anything"},
            )
            self.assertEqual(response.status_code, 503)
            self.assertEqual(response.json()["error_code"], "gateway_token_not_configured")
        # Restore the token for any later tests in the same process.
        os.environ["HERMES_GATEWAY_TOKEN"] = TOKEN


if __name__ == "__main__":
    unittest.main(verbosity=2)
