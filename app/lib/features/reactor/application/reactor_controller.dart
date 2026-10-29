import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/protocol/arc_protocol.dart';
import '../../assistant/assistant_state_machine.dart';
import '../data/arc_ble_transport.dart';
import '../domain/reactor_settings.dart';

/// Snapshot of everything the reactor screen needs. One immutable object keeps the UI
/// rebuild scope tight and makes widget assertions trivial.
class ReactorState {
  const ReactorState({
    required this.link,
    required this.mode,
    required this.settings,
    this.deviceName,
    this.scanResults = const [],
    this.lastError,
    this.isScanning = false,
    this.status,
  });

  final LinkStatus link;
  final ArcMode mode;
  final ReactorSettings settings;
  final String? deviceName;
  final List<ArcDevice> scanResults;
  final String? lastError;
  final bool isScanning;
  final ArcStatus? status;

  bool get isConnected => link == LinkStatus.connected;

  /// Bluetooth adapter availability, as far as the app can tell from the link state.
  /// True whenever the transport has reported anything other than a hard adapter failure.
  bool get hasBluetooth => link != LinkStatus.error || deviceName != null;

  /// Uppercase label for the dashboard tile.
  String get linkLabel => switch (link) {
        LinkStatus.connected => 'CONNECTED',
        LinkStatus.disconnected => 'DISCONNECTED',
        LinkStatus.connecting => 'CONNECTING',
        LinkStatus.reconnecting => 'RECONNECTING',
        LinkStatus.offline => 'OFFLINE',
        LinkStatus.error => 'ERROR',
      };

  /// Voice subsystem label derived from the current reactor mode, so the dashboard does not
  /// need a second source of truth for what the assistant is doing.
  String get voiceLabel => switch (mode) {
        ArcMode.listening => 'LISTENING',
        ArcMode.thinking => 'PROCESSING',
        ArcMode.speaking => 'SPEAKING',
        ArcMode.error => 'ERROR',
        ArcMode.offline => 'UNAVAILABLE',
        _ => 'IDLE',
      };

  ReactorState copyWith({
    LinkStatus? link,
    ArcMode? mode,
    ReactorSettings? settings,
    String? deviceName,
    List<ArcDevice>? scanResults,
    String? lastError,
    bool? isScanning,
    ArcStatus? status,
    bool clearError = false,
  }) {
    return ReactorState(
      link: link ?? this.link,
      mode: mode ?? this.mode,
      settings: settings ?? this.settings,
      deviceName: deviceName ?? this.deviceName,
      scanResults: scanResults ?? this.scanResults,
      lastError: clearError ? null : (lastError ?? this.lastError),
      isScanning: isScanning ?? this.isScanning,
      status: status ?? this.status,
    );
  }
}

/// Owns the BLE link and translates intents into protocol frames.
///
/// Deliberately does NOT own animation arbitration — that is [AssistantStateMachine]'s job.
/// This controller only mirrors the machine's decision onto the hardware, which keeps the
/// offline preview and the device in sync by construction.
class ReactorController extends StateNotifier<ReactorState> {
  ReactorController({
    required ArcBleTransport transport,
    required this.machine,
    required ReactorSettings settings,
  })  : _transport = transport,
        super(ReactorState(
          link: LinkStatus.disconnected,
          mode: settings.mode,
          settings: settings,
        )) {
    _linkSub = _transport.linkStates.listen(_onLinkState);
    _statusSub = _transport.statuses.listen(_onStatus);
  }

  final ArcBleTransport _transport;
  final AssistantStateMachine machine;

  /// Public read-only snapshot. `StateNotifier.state` is protected, so widgets and the
  /// composition root read this instead — it also documents the intended surface.
  ReactorState get snapshot => state;

  StreamSubscription<BleLinkState>? _linkSub;
  StreamSubscription<ArcStatus>? _statusSub;

  /// Monotonic sequence for command frames; the firmware echoes it in NAKs.
  int _sequence = 0;

  /// Last mode pushed, so we never spam identical SET_MODE writes.
  ArcMode? _lastPushedMode;

  /// Last link state seen, cached because [Stream] events are not replayed: an awaiter
  /// that subscribes after `connected` fired would otherwise wait for nothing.
  BleLinkState _lastLink = BleLinkState.disconnected;

  /// Completed when the link becomes live, so [connect] can await it cheaply.
  Completer<void>? _linkOpened;

  StreamSubscription<ArcStatus> get statusStream => _transport.statuses.listen((_) {});

  void _onLinkState(BleLinkState linkState) {
    _lastLink = linkState;
    if (linkState == BleLinkState.connected) {
      final pending = _linkOpened;
      if (pending != null && !pending.isCompleted) pending.complete();
    }
    final link = switch (linkState) {
      BleLinkState.connected => LinkStatus.connected,
      BleLinkState.connecting => LinkStatus.connecting,
      BleLinkState.reconnecting => LinkStatus.reconnecting,
      BleLinkState.disconnected => LinkStatus.disconnected,
      BleLinkState.failed => LinkStatus.error,
    };
    if (link == LinkStatus.connected) {
      machine.markBleConnected();
    } else if (link == LinkStatus.disconnected || link == LinkStatus.error) {
      machine.markBleDisconnected();
    }
    state = this.state.copyWith(link: link, mode: machine.displayedMode);
  }

  void _onStatus(ArcStatus status) {
    this.state = state.copyWith(status: status, mode: status.mode);
  }

  /// Scans and replaces the result list. Throws [BleException] on adapter failure.
  Future<List<ArcDevice>> scan() async {
    state = state.copyWith(isScanning: true, clearError: true);
    try {
      final results = await _transport.scan();
      state = state.copyWith(scanResults: results, isScanning: false);
      return results;
    } on BleException catch (error) {
      state = state.copyWith(isScanning: false, lastError: error.code);
      rethrow;
    }
  }

  /// Connects and pushes the persisted configuration so the device matches the app.
  ///
  /// The link event arrives asynchronously from the platform plugin, so we wait for it
  /// before writing: pushing frames into a half-open link is how config gets silently lost.
  Future<void> connect(ArcDevice device) async {
    state = state.copyWith(link: LinkStatus.connecting, clearError: true);
    try {
      await _transport.connect(device.id);
      state = state.copyWith(deviceName: device.name);
      final linked = await _awaitConnected();
      if (!linked) {
        state = state.copyWith(
          link: LinkStatus.error,
          lastError: 'link_timeout',
        );
        return;
      }
      await applySettings(state.settings);
    } on BleException catch (error) {
      state = state.copyWith(link: LinkStatus.error, lastError: error.code);
    }
  }

  /// Waits until the transport reports a live link, or [timeout] elapses.
  Future<bool> _awaitConnected({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (state.isConnected || _lastLink == BleLinkState.connected) return true;
    // Registered before waiting so an event landing mid-await is never missed.
    final completer = _linkOpened ??= Completer<void>();
    try {
      await completer.future.timeout(timeout);
    } on TimeoutException {
      return state.isConnected;
    } finally {
      _linkOpened = null;
    }
    return state.isConnected;
  }

  Future<void> disconnect() async {
    await _transport.disconnect();
    state = state.copyWith(link: LinkStatus.disconnected);
  }

  /// Pushes the full configuration. Settings are validated first so we never send a
  /// combination the firmware would reject.
  Future<void> applySettings(ReactorSettings settings) async {
    final problems = settings.validate();
    if (problems.isNotEmpty) {
      state = state.copyWith(lastError: problems.first);
      return;
    }
    // Adopt the configuration locally first: the app stays usable offline and the UI
    // preview reflects it even with no device attached (spec §8).
    state = state.copyWith(settings: settings, clearError: true);
    if (!state.isConnected) return;
    await _send(ArcFrame.setLedCount(settings.ledCount, sequence: _nextSequence()));
    await _send(ArcFrame.setBrightness(settings.brightness, sequence: _nextSequence()));
    await _send(ArcFrame.setSpeed(settings.speed, sequence: _nextSequence()));
    final color = settings.customColor;
    if (color != null) {
      await _send(
        ArcFrame.setColor(
          (color >> 16) & 0xFF,
          (color >> 8) & 0xFF,
          color & 0xFF,
          sequence: _nextSequence(),
        ),
      );
    }
    await _send(ArcFrame.setMode(settings.mode, sequence: _nextSequence()));
    _lastPushedMode = settings.mode;
    await _send(ArcFrame.saveConfig(sequence: _nextSequence()));
  }

  /// Sets the assistant mode, routing through the state machine for arbitration.
  Future<void> setMode(ArcMode mode) async {
    final decision = machine.propose(mode);
    state = state.copyWith(mode: decision.mode);
    await _pushMode(decision.mode);
  }

  Future<void> setBrightness(int brightness) async {
    final capped = brightness.clamp(0, 255).toInt();
    state = state.copyWith(
      settings: state.settings.copyWith(brightness: capped),
    );
    if (state.isConnected) {
      await _send(ArcFrame.setBrightness(capped, sequence: _nextSequence()));
    }
  }

  Future<void> setLedCount(int count) async {
    final clamped = count.clamp(1, kMaxLeds).toInt();
    state = state.copyWith(settings: state.settings.copyWith(ledCount: clamped));
    if (state.isConnected) {
      await _send(ArcFrame.setLedCount(clamped, sequence: _nextSequence()));
    }
  }

  Future<void> setSpeed(int speed) async {
    final clamped = speed.clamp(0, 255).toInt();
    state = state.copyWith(settings: state.settings.copyWith(speed: clamped));
    if (state.isConnected) {
      await _send(ArcFrame.setSpeed(clamped, sequence: _nextSequence()));
    }
  }

  /// Pushes a state-machine decision to hardware. No-op when disconnected — the wearer
  /// keeps seeing whatever the firmware is doing, and the app must not block the UI.
  Future<void> syncMachineToDevice() async {
    final mode = machine.displayedMode;
    state = state.copyWith(mode: mode);
    await _pushMode(mode);
  }

  Future<void> _pushMode(ArcMode mode) async {
    if (!state.isConnected) return;
    if (_lastPushedMode == mode) return; // dedupe identical writes (spec §7)
    _lastPushedMode = mode;
    await _send(ArcFrame.setMode(mode, sequence: _nextSequence()));
  }

  Future<void> ping() async {
    if (!state.isConnected) return;
    await _send(ArcFrame.ping(sequence: _nextSequence()));
  }

  Future<ArcConfig?> readConfig() async {
    if (!state.isConnected) return null;
    try {
      return await _transport.readConfig();
    } on BleException catch (error) {
      state = state.copyWith(lastError: error.code);
      return null;
    }
  }

  Future<void> _send(ArcFrame frame) async {
    try {
      await _transport.send(frame);
    } on BleException catch (error) {
      state = state.copyWith(lastError: error.code);
    }
  }

  /// Sequence ids are 1..255 (0 is reserved as "no sequence"), wrapping back to 1.
  int _nextSequence() {
    _sequence = (_sequence + 1) & 0xFF;
    if (_sequence == 0) _sequence = 1;
    return _sequence;
  }

  @override
  void dispose() {
    _linkSub?.cancel();
    _statusSub?.cancel();
    super.dispose();
  }
}
