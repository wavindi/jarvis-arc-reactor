# JARVIS × HERMES — Arc Reactor BLE Protocol

**Protocol version: 1**

This document is the single source of truth for the binary protocol spoken between the
Android application (BLE central) and the Arc Reactor firmware (BLE peripheral).
Implementations: `firmware/src/protocol.h` (C++) and
`app/lib/core/protocol/arc_protocol.dart` (Dart). Both are covered by tests
(`firmware/test/test_protocol.cpp`, `app/test/core/protocol/arc_protocol_test.dart`).

The protocol is intentionally tiny. The phone sends **high-level intent**; the ESP32
generates animation frames locally. Individual LED frames are never streamed over BLE.

---

## 1. GATT layout

One primary service, three characteristics.

| Role | Name | UUID |
|---|---|---|
| Service | Arc Reactor Service | `a5c10001-4a1f-4b8e-9c3d-1e2f3a4b5c60` |
| Write (central → peripheral) | CONTROL | `a5c10002-4a1f-4b8e-9c3d-1e2f3a4b5c60` |
| Read + Notify (peripheral → central) | STATUS | `a5c10003-4a1f-4b8e-9c3d-1e2f3a4b5c60` |
| Read + Write | CONFIGURATION | `a5c10004-4a1f-4b8e-9c3d-1e2f3a4b5c60` |

Device name: `JARVIS-ArcReactor`.
Advertising includes the service UUID so the app can filter scans without connecting.

`CONTROL` uses **write-with-response** so the central learns about transport failures.

### Limits

| Constant | Value |
|---|---|
| `maxPacketSize` | 20 bytes (fits the default ATT MTU of 23 minus 3-byte overhead) |
| `protocolVersion` | 1 |
| `maxLeds` | 256 |
| `maxBrightness` | 255 (firmware additionally enforces a configured hard cap) |

Payloads are 20 bytes or smaller **by construction** — there is no fragmentation layer,
so the protocol works on an unnegotiated MTU. Never send a larger packet: firmware rejects
it with `ERR_PAYLOAD_TOO_LONG`.

---

## 2. Frame format

Every CONTROL packet:

```
offset  size  field
0       1     version      (must be 0x01)
1       1     command      (see command table)
2       1     sequence     (0-255, wraps; echoed in ACK/NAK)
3..19   17    payload      (command-specific, zero-padded)
```

Commands that carry no payload must still be sent as full 4-byte header frames
(packet length 4 is valid; padding is optional).

### Command table

| ID | Name | Payload | Effect |
|---|---|---|---|
| `0x01` | `SET_MODE` | `u8 mode` | Switch animation state (see §4) |
| `0x02` | `SET_COLOR` | `u8 r, u8 g, u8 b` | Primary colour override |
| `0x03` | `SET_BRIGHTNESS` | `u8 level` | 0-255, clamped to configured cap |
| `0x04` | `SET_SPEED` | `u8 level` | 0-255, animation time scale |
| `0x05` | `SET_LED_COUNT` | `u16 count` (little-endian) | Active LED count, 1..256 |
| `0x06` | `STOP_ANIMATION` | — | Freeze current frame (LEDs keep last colour) |
| `0x07` | `GET_STATUS` | — | Reply with STATUS packet on notify |
| `0x08` | `SAVE_CONFIG` | — | Persist current config to NVS |
| `0x09` | `PING` | `u8 tag` | Reply `PONG` echoing `tag` |
| `0x0A` | `CALIBRATE` | `u8 ring, u16 count` | Per-ring LED count for multi-ring builds |
| `0x0B` | `SET_POWER_LIMIT` | `u16 milliamps` | Current budget guard (LED power estimation) |
| `0x0C` | `RESET_CONFIG` | — | Restore firmware defaults |

### STATUS packet (notify from peripheral)

```
offset  size  field
0       1     version
1       1     messageType  (0x80 = STATUS, 0x81 = ACK, 0x82 = NAK, 0x83 = PONG)
2       1     sequence     (echo of the command that caused it; 0x00 for unsolicited)
3       1     mode         (current animation state)
4       1     brightness
5       1     speed
6..7    2     ledCount     (little-endian)
8..9    2     powerMilliamps (little-endian, estimated draw)
10      1     errorCode    (0 when healthy)
11      1     protocolVersion (mirrors byte 0; explicit for parsers)
```

An unsolicited STATUS is sent after a connection is established and whenever the firmware
changes mode autonomously (for example button press, or fallback to standby after a
disconnect timeout).

### Error codes

| Code | Name | Meaning |
|---|---|---|
| `0x00` | `NONE` | — |
| `0x01` | `ERR_BAD_VERSION` | Version byte unsupported |
| `0x02` | `ERR_BAD_COMMAND` | Unknown command ID |
| `0x03` | `ERR_BAD_PAYLOAD` | Wrong length or out-of-range value |
| `0x04` | `ERR_PAYLOAD_TOO_LONG` | Packet exceeded 20 bytes |
| `0x05` | `ERR_UNSAFE_BRIGHTNESS` | Brightness above the configured hard cap |
| `0x06` | `ERR_LED_COUNT_RANGE` | LED count 0 or above `maxLeds` |
| `0x07` | `ERR_POWER_LIMIT` | Requested brightness would exceed the current budget |
| `0x08` | `ERR_NOT_SAVED` | NVS write failed |

`NAK` carries the failing command's sequence number and the error code, so the app can
surface a precise message instead of a generic failure.

---

## 3. Validation rules (firmware is authoritative)

1. A frame shorter than 4 bytes is dropped silently (cannot trust its sequence byte).
2. `version != 1` → `NAK ERR_BAD_VERSION`.
3. Unknown command → `NAK ERR_BAD_COMMAND`.
4. `SET_LED_COUNT 0` or `> maxLeds` → `NAK ERR_LED_COUNT_RANGE`.
5. `SET_BRIGHTNESS` above the configured hard cap → `NAK ERR_UNSAFE_BRIGHTNESS`.
6. A brightness/mode change whose estimated draw exceeds the current budget →
   `NAK ERR_POWER_LIMIT` (the previous state is preserved).
7. Malformed payload length → `NAK ERR_BAD_PAYLOAD`.

Validation happens **before** any LED output changes: a rejected command must never leave
the reactor in a half-applied state.

### Power estimation

```
powerMilliamps = ledCount × 60mA × (brightness / 255)
```

60 mA is the worst-case per-LED draw for WS2812B at full white. Firmware defaults:
`maxLeds = 60`, `powerLimit = 1500 mA`, `hardBrightnessCap = 200`. Defaults are
deliberately conservative — a wearable build must be verified on the bench before raising
them (`docs/HARDWARE.md`).

---

## 4. LED state machine

Primary states (the `SET_MODE` payload maps 1:1 to these IDs):

| ID | State | Animation intent |
|---|---|---|
| `0x00` | `STANDBY` | Slow blue breathing |
| `0x01` | `LISTENING` | Responsive cyan pulse |
| `0x02` | `THINKING` | Rotating blue sweep |
| `0x03` | `SPEAKING` | Pulsing cyan |
| `0x04` | `NOTIFICATION` | Short configurable flash |
| `0x05` | `SUCCESS` | Green double pulse |
| `0x06` | `WARNING` | Amber slow blink |
| `0x07` | `ERROR` | Red triple flash |
| `0x08` | `CHARGING` | Green breathing |
| `0x09` | `LOW_BATTERY` | Amber low-intensity pulse |
| `0x0A` | `OFFLINE` | Dim violet breathing |
| `0x0B` | `CUSTOM` | Uses `SET_COLOR` value with a solid fade |

### Priorities

Higher number wins when two states compete:

```
ERROR (70) > WARNING (60) > LOW_BATTERY (50) > LISTENING (40) > SPEAKING (35)
          > THINKING (30) > NOTIFICATION (20) > SUCCESS (15) > CHARGING (10)
          > CUSTOM (5) > OFFLINE (4) > STANDBY (0)
```

Temporary states (`NOTIFICATION`, `SUCCESS`, `ERROR`, `WARNING`) hold for a bounded
duration and then revert to the state that was active before them. A higher-priority
state arriving during a temporary state pre-empts it; when it finishes, the reactor
returns to the previous *stable* state, not to a stack of exhausted temporaries.

### Disconnect behaviour

If the central disconnects while in any active state, the firmware starts a
**30-second** grace timer and then falls back to `OFFLINE` (dim violet breathing).
It must never freeze on the last frame and never spin at full brightness unattended.

---

## 5. Reconnection and timing

- The peripheral advertises continuously while disconnected.
- The central reconnects with exponential backoff: 1 s, 2 s, 4 s, 8 s, capped at 30 s,
  reset after a session stays up for 60 s.
- Every CONTROL write is acknowledged by `ACK`/`NAK`; the app uses a 3-second timeout and
  retries an unacknowledged *idempotent* command once. `SAVE_CONFIG` and `RESET_CONFIG`
  are never auto-retried.
- `PING` doubles as a liveness probe; three consecutive timeouts (9 s) mark the link as
  `ERROR` in the UI and trigger a reconnect.

---

## 6. Configuration persistence

`CONFIGURATION` stores (little-endian): mode, brightness, speed, ledCount.
`SAVE_CONFIG` writes it to NVS and replies `ACK`. On boot the firmware loads the stored
configuration, clamps it against current safety caps, and starts in the stored mode —
except that it always starts in `STANDBY` if the stored mode was a temporary state.

`RESET_CONFIG` restores firmware defaults (`STANDBY`, brightness 128, speed 128,
ledCount 24).
