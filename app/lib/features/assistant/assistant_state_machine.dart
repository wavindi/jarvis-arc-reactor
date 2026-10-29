/// Centralized assistant state machine (docs/PROTOCOL.md §4, project spec §7).
///
/// One owner of "what is the reactor showing and why". Every subsystem (voice, Hermes,
/// BLE, phone events) proposes a state here; arbitration and expiry live in this class
/// only. Dependency-free so it is unit testable without Flutter bindings.
library;

import '../../core/protocol/arc_protocol.dart';

/// High-level condition shown on the dashboard.
enum LinkStatus { connected, disconnected, connecting, reconnecting, offline, error }

/// Events that can request a reactor state. Kept explicit so the priority table is
/// auditable against the spec.
enum StateTrigger {
  voiceStart,
  voiceCaptured,
  voiceThinking,
  voiceSpeaking,
  voiceStop,
  notification,
  callIncoming,
  lowBattery,
  charging,
  hermesOffline,
  bleDisconnected,
  error,
  reset,
}

/// Result of proposing a state: what should be displayed, and whether it changed.
class StateDecision {
  const StateDecision({required this.mode, required this.changed, this.requested});

  final ArcMode mode;
  final bool changed;

  /// The mode the caller asked for, when it did not win arbitration (useful for logging
  /// and for the UI to explain why the reactor shows something else).
  final ArcMode? requested;
}

/// Owns the reactor's animation state.
///
/// Two arbitration regimes, because a single priority table cannot express both:
///
///  1. **An active voice interaction owns the display.** Its lifecycle
///     (listening → thinking → speaking) must progress in order even though the table
///     ranks LISTENING above THINKING. Only a genuinely higher-priority *alert*
///     (ERROR) or a BLE drop may interrupt it.
///  2. **Everything else is arbitrated by the priority table** in PROTOCOL.md §4, so a
///     notification never interrupts a live voice turn and a low-priority blinking event
///     cannot mask an error.
///
/// Temporary states (notification/success/warning/error) hold for their duration, then
/// revert to the last stable state — never to an exhausted temporary.
class AssistantStateMachine {
  AssistantStateMachine({this.now = _defaultNow});

  /// Injectable clock so tests can advance time without sleeping.
  final DateTime Function() now;

  static DateTime _defaultNow() => DateTime.now();

  ArcMode _stableMode = ArcMode.standby;
  ArcMode? _temporaryMode;
  DateTime? _temporaryUntil;
  bool _bleLinkDown = false;
  DateTime? _bleDownSince;

  /// Non-null while the user is in a push-to-talk interaction.
  ArcMode? _voiceMode;

  /// How long the reactor keeps its state after BLE drops before showing OFFLINE.
  static const Duration bleGracePeriod = Duration(seconds: 30);

  bool get isVoiceActive => _voiceMode != null;

  ArcMode get displayedMode {
    // 1. A BLE drop past the grace window is the strongest visual signal: the wearer must
    //    be able to tell the reactor is disconnected.
    if (_blePastGrace) return ArcMode.offline;

    // 2. An unexpired temporary alert (error/warning) outranks the voice session; a mere
    //    notification does not, so a chatty phone cannot mask a live turn.
    final temporary = activeTemporary;
    if (temporary != null && !_voiceOwnsDisplay(temporary)) return temporary;

    // 3. The active voice turn owns the display.
    final voice = _voiceMode;
    if (voice != null) return voice;

    // 4. Otherwise the stable state, or the temporary if it is still running.
    return temporary ?? _stableMode;
  }

  /// The state the reactor returns to once temporaries and voice turns finish.
  ArcMode get stableMode => _blePastGrace ? ArcMode.offline : _stableMode;

  bool get isBleLinkDown => _bleLinkDown;

  bool get hasListener => true;

  bool get _blePastGrace {
    if (!_bleLinkDown) return false;
    final since = _bleDownSince;
    if (since == null) return false;
    return now().difference(since) >= bleGracePeriod;
  }

  /// The temporary currently within its duration window, if any.
  ArcMode? get activeTemporary {
    final mode = _temporaryMode;
    final until = _temporaryUntil;
    if (mode == null || until == null) return null;
    if (!now().isBefore(until)) return null;
    return mode;
  }

  bool get hasActiveTemporary => activeTemporary != null;

  /// Whether a temporary alert is allowed to hide the active voice state.
  bool _voiceOwnsDisplay(ArcMode temporary) {
    // ERROR outranks any voice state (70 > 40); WARNING/NOTIFICATION/etc. do not.
    return _voiceMode != null && temporary.priority < ArcMode.error.priority;
  }

  /// Proposes a mode. Returns the decision for the caller to push to BLE.
  StateDecision propose(ArcMode candidate) {
    final before = displayedMode;

    if (candidate.isTemporary) {
      // Temporaries pre-empt only when they outrank whatever is displayed, so a phone
      // notification cannot interrupt a live turn (spec §6).
      if (candidate.priority >= displayedMode.priority || _voiceMode == null) {
        _temporaryMode = candidate;
        _temporaryUntil = now().add(candidate.temporaryDuration);
      }
    } else if (_voiceMode != null && _isVoiceState(candidate)) {
      // Voice lifecycle advances in its own order, bypassing the priority table.
      _voiceMode = candidate;
      _clearTemporary();
    } else if (_isVoiceState(candidate)) {
      // Starting a new interaction: adopt the voice session and clear stale flashes.
      _voiceMode = candidate;
      _clearTemporary();
      if (candidate == ArcMode.listening) _stableMode = ArcMode.listening;
    } else {
      if (candidate.priority >= _stableMode.priority) {
        _stableMode = candidate;
      }
    }

    final after = displayedMode;
    return StateDecision(
      mode: after,
      changed: after != before,
      requested: after != candidate ? candidate : null,
    );
  }

  /// Maps a high-level trigger to a mode and applies it.
  StateDecision trigger(StateTrigger trigger) {
    switch (trigger) {
      case StateTrigger.voiceStart:
        return propose(ArcMode.listening);
      case StateTrigger.voiceCaptured:
        // Recording stopped; the request is on its way to Hermes.
        return propose(ArcMode.thinking);
      case StateTrigger.voiceThinking:
        return propose(ArcMode.thinking);
      case StateTrigger.voiceSpeaking:
        return propose(ArcMode.speaking);
      case StateTrigger.voiceStop:
        _voiceMode = null;
        _clearTemporary();
        _stableMode = ArcMode.standby;
        return StateDecision(mode: displayedMode, changed: true);
      case StateTrigger.notification:
        return propose(ArcMode.notification);
      case StateTrigger.callIncoming:
        return propose(ArcMode.notification);
      case StateTrigger.lowBattery:
        return propose(ArcMode.lowBattery);
      case StateTrigger.charging:
        return propose(ArcMode.charging);
      case StateTrigger.hermesOffline:
        return propose(ArcMode.offline);
      case StateTrigger.bleDisconnected:
        markBleDisconnected();
        return StateDecision(mode: displayedMode, changed: true);
      case StateTrigger.error:
        return propose(ArcMode.error);
      case StateTrigger.reset:
        _voiceMode = null;
        _stableMode = ArcMode.standby;
        _clearTemporary();
        return StateDecision(mode: ArcMode.standby, changed: true);
    }
  }

  /// BLE dropped: keep the current animation during the grace window, then OFFLINE.
  void markBleDisconnected() {
    _bleLinkDown = true;
    _bleDownSince = now();
  }

  /// BLE reconnected: resume the stable state immediately.
  void markBleConnected() {
    _bleLinkDown = false;
    _bleDownSince = null;
  }

  /// Expires a finished temporary and reports the mode to fall back to.
  /// Call from a periodic tick so the UI follows the firmware's own timer.
  StateDecision? tick() {
    final mode = _temporaryMode;
    final until = _temporaryUntil;
    if (mode == null || until == null) return null;
    if (now().isBefore(until)) return null;
    _clearTemporary();
    return StateDecision(mode: displayedMode, changed: true);
  }

  void _clearTemporary() {
    _temporaryMode = null;
    _temporaryUntil = null;
  }

  static bool _isVoiceState(ArcMode mode) =>
      mode == ArcMode.listening || mode == ArcMode.thinking || mode == ArcMode.speaking;
}
