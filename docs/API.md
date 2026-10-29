# Gateway API v1

Base URL: your gateway behind TLS, e.g. `https://hermes.example.com`.

Auth: `Authorization: Bearer <HERMES_GATEWAY_TOKEN>` on every endpoint except `/health`.
Without a configured token the gateway returns `503 gateway_token_not_configured` — it fails
closed rather than exposing an open agent endpoint.

## `GET /api/v1/health` (public)

Lets the app distinguish "network down" from "token wrong" without presenting credentials.

```json
{ "status": "ok", "api_version": "1", "gateway_version": "1.0.0",
  "hermes_binary": "/home/user/.local/bin/hermes", "hermes_available": true,
  "active_sessions": 1 }
```

## `GET /api/v1/capabilities` (auth)

```json
{ "api_version": "1",
  "features": { "chat": true, "streaming": true, "tool_events": false,
                "sessions": true, "offline_local_led": true },
  "limits": { "max_message_chars": 8000, "turn_timeout_seconds": 120 } }
```

`tool_events` is `false` because the CLI returns text only; structured tool events would
need a different Hermes interface. The app does not claim tool status it cannot observe.

## `POST /api/v1/chat` (auth)

```json
{ "request_id": "uuid", "session_id": "jarvis-mobile",
  "message": "chhal el wa9t", "confirmed": false, "client_timestamp": 1760000000000 }
```

Response:

```json
{ "request_id": "…", "session_id": "jarvis-mobile", "message_id": "…",
  "timestamp": 1760000000123, "message_type": "assistant_message",
  "content": "…", "status": "ok", "error_code": null,
  "tool_events": [], "duration_ms": 812 }
```

`session_id` maps to a Hermes session: the same id keeps one continuous conversation.

`confirmed` marks actions the user explicitly approved (email, delete, purchase). Reserved
for the sensitive-action flow; the CLI path currently honours agent-side confirmation.

### Errors

Uniform envelope so the client parses one shape:

```json
{ "status": "error", "error_code": "hermes_timeout" }
```

| Code | HTTP | Meaning |
|---|---|---|
| `unauthorized` | 401 | Missing/wrong bearer token |
| `gateway_token_not_configured` | 503 | Server not configured — fail closed |
| `hermes_timeout` | 502 | Agent exceeded `HERMES_TURN_TIMEOUT` |
| `hermes_binary_missing` | 502 | `hermes` not on PATH |
| `hermes_exit_N` / `hermes_empty_response` | 502 | Agent failed or returned nothing |

422 means schema validation (empty or oversized message).

## `WS /api/v1/events`

Connect with `?token=<token>` (WebSocket clients cannot always set headers). Bad token →
close code `4401`.

Client sends: `{"message": "…", "session_id": "…"}`

Server frames:

```json
{"type":"status","status":"thinking"}
{"type":"delta","content":"partial text"}
{"type":"final","content":"full reply"}
{"type":"error","error_code":"hermes_timeout"}
```

## Environment

| Var | Required | Default |
|---|---|---|
| `HERMES_GATEWAY_TOKEN` | yes | — (gateway refuses to serve without it) |
| `HERMES_BIN` | no | `hermes` on PATH |
| `HERMES_TURN_TIMEOUT` | no | `120` seconds |
