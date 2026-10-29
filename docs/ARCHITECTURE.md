# Architecture

## Principle

Each subsystem is replaceable and independently testable. Nothing reaches sideways:

```
        ┌──────────────────────────────────────────────┐
        │                  Flutter UI                  │
        │   dashboard · control · settings (pure)      │
        └───────────────┬──────────────────────────────┘
                        │ reads immutable snapshots
        ┌───────────────▼──────────────────────────────┐
        │              Controllers (Riverpod)          │
        │   ReactorController · VoiceController        │
        └──┬────────────┬───────────────┬─────────────┘
           │            │               │
   ┌───────▼─────┐ ┌────▼──────┐ ┌──────▼───────┐
   │StateMachine │ │ArcBle     │ │SpeechProvider│
   │(arbitration)│ │Transport  │ │(STT + TTS)   │
   └─────────────┘ └────┬──────┘ └──────────────┘
                        │
              ┌─────────▼──────────┐   ┌──────────────────┐
              │ flutter_reactive_ble│  │   HermesClient   │
              └─────────┬──────────┘   └────────┬─────────┘
                        │ BLE                 │ HTTPS/WSS
                 Arc Reactor           Hermes gateway
```

Key decisions:

- **`AssistantStateMachine` owns animation arbitration.** Not the UI, not the BLE layer.
  Both the on-screen preview and the bytes written to hardware derive from the same
  decision, so they cannot disagree.
- **`ArcBleTransport` is an interface.** `FakeArcTransport` drives the entire app in tests,
  including byte-level assertions on outgoing frames — no hardware needed.
- **`SpeechProvider` is an interface** for both recognition and synthesis, so provider
  choice is configuration, not code.
- **`HermesClient` is the only networked component.** Everything else works offline.

## The two-regime state machine

A single flat priority table cannot express both requirements, and the naive version
deadlocked (a live turn sat at LISTENING because `listening > thinking`):

1. **An active voice turn owns the display.** LISTENING → THINKING → SPEAKING progresses in
   lifecycle order. Only ERROR or a BLE drop interrupts it, so a chatty phone cannot mask a
   live turn.
2. **Everything else** is arbitrated by the priority table (PROTOCOL.md §4).

Temporary states (notification/success/warning/error) hold for their duration and revert to
the last *stable* state, never to an exhausted temporary. BLE loss keeps the current
animation during a 30 s grace window, then shows OFFLINE.

## Gateway, not a second agent

The gateway spawns the supported CLI (`hermes chat -q … --continue … --create-if-missing`).
Consequences that matter:

- Memory, skills, tools and workflows are the *same* ones Telegram uses.
- Upgrading Hermes upgrades the mobile backend; no agent internals are imported.
- It is stateless apart from a session-id map, so it can be restarted freely.

Failure handling is explicit: agent errors map to `502` with an `error_code`, and the app
shows the failure instead of inventing an answer.

## Offline-first boundaries

| Works offline | Needs network |
|---|---|
| BLE scan / connect / reconnect | Hermes conversations |
| All LED modes, colours, brightness | Hermes tools and memory sync |
| Animation preview | Cloud STT / TTS (if selected) |
| Settings + persistence | |
| Battery / charging / connectivity events | |
| On-device STT/TTS *if* packs installed | |
