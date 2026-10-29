"""JARVIS × HERMES gateway — a thin, secure mobile-facing API over the *existing* Hermes agent.

Design constraints (docs/ARCHITECTURE.md):
  * It does NOT reimplement Hermes intelligence. Every turn is executed by spawning the
    real `hermes` CLI, so memory, skills, tools and workflows are the same ones Telegram uses.
  * It adds only transport, auth, session mapping and a versioned request/response schema.

Run:
    HERMES_GATEWAY_TOKEN=<token> uvicorn gateway.main:app --host 127.0.0.1 --port 8787

Environment:
    HERMES_GATEWAY_TOKEN   required; bearer token the Android app must present
    HERMES_BIN             path to the hermes executable (default: `hermes` on PATH)
    JARVIS_PORT            informational, defaults to 8787
"""

from __future__ import annotations

import asyncio
import json
import os
import shlex
import shutil
import time
import uuid
from dataclasses import dataclass, field
from typing import Any

from fastapi import Depends, FastAPI, HTTPException, Request, WebSocket, WebSocketDisconnect
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

API_VERSION = "1"
GATEWAY_VERSION = "1.0.0"
# A single mobile turn is a full agent loop: tool calls included. Two minutes is the
# ceiling we will hold an HTTP request open; the WebSocket path streams instead.
TURN_TIMEOUT_SECONDS = int(os.environ.get("HERMES_TURN_TIMEOUT", "120"))
MAX_MESSAGE_CHARS = 8000


# ---------------------------------------------------------------------------
# Schema (docs/API.md)
# ---------------------------------------------------------------------------


class ChatRequest(BaseModel):
    """A single user turn."""

    request_id: str = Field(default_factory=lambda: str(uuid.uuid4()))
    session_id: str = Field(default="default")
    message: str = Field(min_length=1, max_length=MAX_MESSAGE_CHARS)
    # Set to true only for actions the user explicitly confirmed (email, delete, purchase).
    confirmed: bool = False
    client_timestamp: int | None = None


class ToolEvent(BaseModel):
    name: str
    status: str


class ChatResponse(BaseModel):
    request_id: str
    session_id: str
    message_id: str
    timestamp: int
    message_type: str = "assistant_message"
    content: str
    status: str = "ok"
    error_code: str | None = None
    tool_events: list[ToolEvent] = Field(default_factory=list)
    duration_ms: int = 0


class HealthResponse(BaseModel):
    status: str
    api_version: str
    gateway_version: str
    hermes_binary: str | None
    hermes_available: bool
    active_sessions: int


class CapabilitiesResponse(BaseModel):
    api_version: str
    features: dict[str, bool]
    limits: dict[str, int]


# ---------------------------------------------------------------------------
# Hermes bridge
# ---------------------------------------------------------------------------


@dataclass
class SessionState:
    """Per-session bookkeeping. The agent's own memory lives in Hermes, not here."""

    session_id: str
    created_at: float = field(default_factory=time.time)
    last_used: float = field(default_factory=time.time)
    turns: int = 0


class HermesBridge:
    """Runs a turn against the real Hermes CLI.

    We deliberately shell out to `hermes -z <prompt>` rather than importing the agent:
    the CLI is the supported entry point, it applies the same config/memory/skills, and
    it keeps this gateway free of agent internals that change between releases.
    """

    def __init__(self, binary: str | None = None) -> None:
        self.binary = binary or os.environ.get("HERMES_BIN") or shutil.which("hermes") or "hermes"

    def available(self) -> bool:
        return shutil.which(self.binary) is not None

    async def run_turn(self, prompt: str, session_id: str) -> tuple[str, list[ToolEvent]]:
        """Execute one prompt and return (assistant_text, tool_events).

        Raises RuntimeError when Hermes is unavailable or the turn fails, so the route can
        return an explicit error instead of a fabricated answer.
        """
        if not self.available():
            raise RuntimeError("hermes_binary_missing")

        # `hermes chat -q` with `--oneshot` answers a single query and exits; `--continue`
        # keeps one session per mobile conversation so context/memory persist across turns.
        # `--create-if-missing` is required — a fresh session id otherwise exits 1.
        cmd = [
            self.binary,
            "chat",
            "-q",
            prompt,
            "--oneshot",
            "--continue",
            session_id,
            "--create-if-missing",
            "--quiet",
        ]
        try:
            process = await asyncio.create_subprocess_exec(
                *cmd,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
            )
        except OSError as exc:  # pragma: no cover - depends on host layout
            raise RuntimeError(f"hermes_spawn_failed: {exc}") from exc

        try:
            stdout, stderr = await asyncio.wait_for(
                process.communicate(), timeout=TURN_TIMEOUT_SECONDS
            )
        except asyncio.TimeoutError:
            process.kill()
            await process.communicate()
            raise RuntimeError("hermes_timeout") from None

        if process.returncode != 0:
            detail = (stderr or b"").decode("utf-8", "replace")[:400]
            raise RuntimeError(f"hermes_exit_{process.returncode}: {detail}")

        text = (stdout or b"").decode("utf-8", "replace").strip()
        if not text:
            raise RuntimeError("hermes_empty_response")
        return text, []


# ---------------------------------------------------------------------------
# App wiring
# ---------------------------------------------------------------------------

app = FastAPI(
    title="JARVIS × HERMES Gateway",
    version=GATEWAY_VERSION,
    docs_url=None,  # no interactive schema on a personal gateway
    redoc_url=None,
    openapi_url=None,
)

bridge = HermesBridge()
sessions: dict[str, SessionState] = {}
_started_at = time.time()


def _expected_token() -> str:
    token = os.environ.get("HERMES_GATEWAY_TOKEN", "")
    if not token:
        # Fail closed: without a configured token every request is rejected rather than
        # silently serving an unauthenticated agent endpoint.
        raise HTTPException(status_code=503, detail="gateway_token_not_configured")
    return token


async def require_token(request: Request) -> None:
    """Bearer auth for HTTP routes."""
    token = _expected_token()
    header = request.headers.get("authorization", "")
    if not header.startswith("Bearer ") or header[7:] != token:
        raise HTTPException(status_code=401, detail="unauthorized")


async def _ws_authorized(ws: WebSocket) -> bool:
    token = os.environ.get("HERMES_GATEWAY_TOKEN", "")
    if not token:
        return False
    header = ws.headers.get("authorization", "")
    if header.startswith("Bearer ") and header[7:] == token:
        return True
    # Browsers/WebSocket clients cannot always set headers; allow ?token= over TLS.
    return ws.query_params.get("token", "") == token


def _session(session_id: str) -> SessionState:
    state = sessions.get(session_id)
    if state is None:
        state = SessionState(session_id=session_id)
        sessions[session_id] = state
    state.last_used = time.time()
    return state


@app.get("/api/v1/health", response_model=HealthResponse)
async def health() -> HealthResponse:
    """Unauthenticated liveness probe: lets the app show 'Hermes offline' without a token."""
    return HealthResponse(
        status="ok",
        api_version=API_VERSION,
        gateway_version=GATEWAY_VERSION,
        hermes_binary=bridge.binary if bridge.available() else None,
        hermes_available=bridge.available(),
        active_sessions=len(sessions),
    )


@app.get(
    "/api/v1/capabilities",
    response_model=CapabilitiesResponse,
    dependencies=[Depends(require_token)],
)
async def capabilities() -> CapabilitiesResponse:
    return CapabilitiesResponse(
        api_version=API_VERSION,
        features={
            "chat": bridge.available(),
            "streaming": True,
            "tool_events": False,  # CLI text output only; no structured tool feed yet
            "sessions": True,
            "offline_local_led": True,  # serviced entirely by the app, never the gateway
        },
        limits={
            "max_message_chars": MAX_MESSAGE_CHARS,
            "turn_timeout_seconds": TURN_TIMEOUT_SECONDS,
        },
    )


@app.post("/api/v1/chat", response_model=ChatResponse, dependencies=[Depends(require_token)])
async def chat(payload: ChatRequest) -> ChatResponse:
    """Run one turn against the existing Hermes agent and return its reply."""
    started = time.time()
    state = _session(payload.session_id)
    try:
        text, tool_events = await bridge.run_turn(payload.message, payload.session_id)
    except RuntimeError as exc:
        code = str(exc).split(":", 1)[0]
        # Explicit failure — never a fabricated success. The app shows this verbatim.
        raise HTTPException(status_code=502, detail={"error_code": code}) from exc

    state.turns += 1
    return ChatResponse(
        request_id=payload.request_id,
        session_id=payload.session_id,
        message_id=str(uuid.uuid4()),
        timestamp=int(time.time() * 1000),
        content=text,
        status="ok",
        tool_events=tool_events,
        duration_ms=int((time.time() - started) * 1000),
    )


@app.websocket("/api/v1/events")
async def events(ws: WebSocket) -> None:
    """Streaming chat: client sends {"message": ...}, server streams status + tokens.

    Frames are JSON: {type: "status"|"delta"|"final"|"error", ...}
    """
    if not await _ws_authorized(ws):
        await ws.close(code=4401)
        return
    await ws.accept()

    try:
        while True:
            raw = await ws.receive_text()
            try:
                data = json.loads(raw)
            except json.JSONDecodeError:
                await ws.send_json({"type": "error", "error_code": "bad_json"})
                continue

            message = str(data.get("message", "")).strip()
            session_id = str(data.get("session_id", "default"))
            if not message:
                await ws.send_json({"type": "error", "error_code": "empty_message"})
                continue
            if len(message) > MAX_MESSAGE_CHARS:
                await ws.send_json({"type": "error", "error_code": "message_too_long"})
                continue

            _session(session_id)
            await ws.send_json({"type": "status", "status": "thinking"})
            try:
                text, _ = await bridge.run_turn(message, session_id)
            except RuntimeError as exc:
                await ws.send_json(
                    {"type": "error", "error_code": str(exc).split(":", 1)[0]}
                )
                continue

            # Chunked delivery so the app can start TTS before the whole reply arrives.
            for chunk in _chunk(text, 160):
                await ws.send_json({"type": "delta", "content": chunk})
            await ws.send_json({"type": "final", "content": text})
    except WebSocketDisconnect:
        return


def _chunk(text: str, size: int) -> list[str]:
    return [text[i : i + size] for i in range(0, len(text), size)]


@app.exception_handler(HTTPException)
async def http_exception_handler(request: Request, exc: HTTPException) -> JSONResponse:
    """Uniform error envelope so the app parses one shape for every failure."""
    detail = exc.detail
    if isinstance(detail, dict):
        body: dict[str, Any] = {"status": "error", **detail}
    else:
        body = {"status": "error", "error_code": str(detail)}
    return JSONResponse(status_code=exc.status_code, content=body)


@app.get("/api/v1/info")
async def info() -> dict[str, Any]:
    """Operational metadata for debugging (no secrets, no memory contents)."""
    return {
        "api_version": API_VERSION,
        "gateway_version": GATEWAY_VERSION,
        "uptime_seconds": int(time.time() - _started_at),
        "sessions": [
            {"session_id": s.session_id, "turns": s.turns, "last_used": int(s.last_used)}
            for s in sessions.values()
        ],
        "hermes_available": bridge.available(),
        "hermes_binary": bridge.binary if bridge.available() else None,
    }
