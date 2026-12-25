# JARVIS × HERMES — Android AI Companion + Wearable Arc Reactor

[![Tests](https://github.com/wavindi/jarvis-arc-reactor/actions/workflows/tests.yml/badge.svg)](https://github.com/wavindi/jarvis-arc-reactor/actions/workflows/tests.yml)

A personal AI companion. Your existing **Hermes** agent runs on a VPS; an Android app is its
voice and body; a wearable **Arc Reactor** (Seeed XIAO ESP32-C3 + WS2812B) is its face.

```
Flutter app ──HTTPS/WSS──▶ Hermes gateway ──▶ your existing Hermes agent
      │                                          (same memory, skills, tools)
      └──BLE──▶ Arc Reactor (ESP32-C3 + WS2812B)
```

Hermes is **not** reimplemented or duplicated. The gateway is transport + auth only.

## Status — what is verified, and what is not

This section is deliberately blunt. Nothing here is claimed beyond what was executed.

| Component | State | Evidence |
|---|---|---|
| Firmware compiles for XIAO ESP32-C3 | **Verified** | `pio run -e xiao_esp32c3` → SUCCESS, 5.7% RAM, 54.7% flash |
| Firmware protocol/validation tests | **22/22 pass** | `pio test -e native` |
| Gateway auth, schema, errors, WebSocket | **11/11 pass** | `python -m unittest discover -s gateway/tests -t .` |
| Gateway reaches the real Hermes agent | **Verified live** | Bridge returned `JARVIS_LINK_OK` from the running agent |
| Flutter static analysis | **Clean** | `flutter analyze` → No issues found |
| Flutter tests (protocol, state machine, power, controller, voice, widgets) | **93/93 pass** | `flutter test` |
| Android APK build | **NOT verified** | no Android SDK in the build environment |
| Real BLE round-trip on hardware | **NOT verified** | no XIAO board or LEDs available |
| Wiring instructions for battery/LED power | **Deliberately absent** | pack and power electronics are unconfirmed |

Wire format parity between `firmware/src/protocol.cpp` and
`app/lib/core/protocol/arc_protocol.dart` is enforced by mirrored tests on both sides
(same byte vectors, same validation rules).

## Layout

```
firmware/   PlatformIO project (ESP32-C3) + native unit tests
app/        Flutter Android application (clean architecture, Riverpod)
gateway/    FastAPI bridge: POST /api/v1/chat, GET /health, /capabilities, WS /events
docs/       PROTOCOL.md (BLE spec), API.md, ARCHITECTURE.md, SECURITY.md
```

## Run the gateway

```bash
export HERMES_GATEWAY_TOKEN="$(python3 -c 'import secrets;print(secrets.token_urlsafe(32))')"
python -m venv .venv-gateway && .venv-gateway/bin/pip install fastapi 'uvicorn[standard]'
.venv-gateway/bin/uvicorn gateway.main:app --host 127.0.0.1 --port 8787
```

Put it behind TLS (Caddy/nginx) — the token is a bearer credential and must never cross
plaintext HTTP. Then enter the URL and token in the app's Settings screen; the token is
stored in the Android Keystore.

The gateway shells out to `hermes chat -q … --continue <session> --create-if-missing`, so
each mobile conversation maps to one Hermes session and shares the agent's memory.

## Build

```bash
# firmware
cd firmware && pio run -e xiao_esp32c3 && pio run -e xiao_esp32c3 -t upload

# tests
cd firmware && pio test -e native
cd app && flutter test && flutter analyze

# app (needs Android SDK)
cd app && flutter build apk --release
```

## Security posture

- The app holds **only** the gateway bearer token (Keystore-backed). No Hermes key, no VPS
  credentials, ever.
- HTTPS/WSS only; the settings screen refuses a non-TLS URL for any non-local host.
- Fail-closed: with no `HERMES_GATEWAY_TOKEN` configured, the gateway rejects every request
  rather than serving an open agent endpoint.
- No hidden recording. Voice capture is push-to-talk, user-initiated, and the UI states
  when a provider needs the network.
- Notification *content* is never read. Battery, charging and connectivity only.

## Known limits

- Hermes needs the network. Offline the app still scans, connects, animates, edits settings
  and previews the reactor — it says "Hermes offline" rather than pretending.
- Tunisian Derja has no stock Android language pack; the recogniser requests `ar-TN` and
  falls back through MSA/French/English, and the UI says so.
- LED geometry is not hardcoded: LED count, brightness and current budget are configurable
  and validated against a power model before anything is sent to the hardware.
