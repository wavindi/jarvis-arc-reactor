import 'dart:async';
import 'dart:typed_data';

import 'package:jarvis_arc/core/protocol/arc_protocol.dart';
import 'package:jarvis_arc/features/reactor/data/arc_ble_transport.dart';

/// In-memory transport used by widget/unit tests and by the "Demo reactor" mode.
///
/// It records every frame the app sends so tests can assert on the exact bytes that would
/// reach the ESP32, and it echoes plausible status notifications so the UI's status path is
/// exercised without hardware.
class FakeArcTransport implements ArcBleTransport {
  FakeArcTransport({
    this.scanResults = const [
      ArcDevice(id: 'fake-arc-1', name: 'Arc Reactor', rssi: -52),
    ],
    this.failScan = false,
    this.failConnect = false,
  });

  final List<ArcDevice> scanResults;
  final bool failScan;
  final bool failConnect;

  final _linkController = StreamController<BleLinkState>.broadcast();
  final _statusController = StreamController<ArcStatus>.broadcast();

  /// Every frame passed to [send], in order.
  final List<ArcFrame> sent = [];

  String? _deviceId;
  ArcMode _mode = ArcMode.standby;
  int _ledCount = 24;
  int _brightness = 90;

  @override
  Stream<BleLinkState> get linkStates => _linkController.stream;

  @override
  Stream<ArcStatus> get statuses => _statusController.stream;

  @override
  String? get connectedDeviceId => _deviceId;

  @override
  Future<List<ArcDevice>> scan({Duration timeout = const Duration(seconds: 8)}) async {
    if (failScan) throw const BleException('scan_failed', 'fake scan failure');
    return List<ArcDevice>.from(scanResults);
  }

  @override
  Future<void> connect(String deviceId) async {
    if (failConnect) throw const BleException('connect_failed', 'fake connect failure');
    _linkController.add(BleLinkState.connecting);
    _deviceId = deviceId;
    _linkController.add(BleLinkState.connected);
    // Emulate the initial STATUS notification a real device pushes after subscribe.
    _emitStatus();
  }

  @override
  Future<void> disconnect() async {
    _deviceId = null;
    _linkController.add(BleLinkState.disconnected);
  }

  @override
  Future<void> send(ArcFrame frame) async {
    if (_deviceId == null) throw const BleException('not_connected');
    sent.add(frame);
    // Track state locally so status reads reflect what was commanded, like the firmware.
    if (frame.command == ArcCommand.setMode && frame.mode != null) {
      _mode = frame.mode!;
    } else if (frame.command == ArcCommand.setBrightness && frame.brightness != null) {
      _brightness = frame.brightness!;
    } else if (frame.command == ArcCommand.setLedCount && frame.ledCount != null) {
      _ledCount = frame.ledCount!;
    }
    _emitStatus();
  }

  @override
  Future<ArcConfig> readConfig() async {
    if (_deviceId == null) throw const BleException('not_connected');
    return ArcConfig(
      protocolVersion: kProtocolVersion,
      ledCount: _ledCount,
      brightness: _brightness,
      speed: 128,
      mode: _mode,
      saved: true,
    );
  }

  /// Simulates the device dropping the link (used by reconnection tests).
  void simulateDrop() {
    _deviceId = null;
    _linkController.add(BleLinkState.disconnected);
  }

  /// Simulates reconnection succeeding.
  void simulateReconnect([String deviceId = 'fake-arc-1']) {
    _deviceId = deviceId;
    _linkController.add(BleLinkState.connected);
    _emitStatus();
  }

  /// Pushes an out-of-band status (e.g. device-side error) into the stream.
  void emitStatus(ArcStatus status) => _statusController.add(status);

  void _emitStatus() {
    _statusController.add(
      ArcStatus(
        messageType: ArcMessageType.status,
        sequence: 0,
        mode: _mode,
        brightness: _brightness,
        speed: 128,
        ledCount: _ledCount,
        powerMilliamps: 0,
        error: ArcError.none,
        protocolVersion: kProtocolVersion,
      ),
    );
  }

  @override
  Future<void> dispose() async {
    await _linkController.close();
    await _statusController.close();
  }
}

/// Convenience: the raw bytes of the last frame sent, for byte-level assertions.
Uint8List lastFrameBytes(FakeArcTransport transport) =>
    Uint8List.fromList(transport.sent.last.toBytes());
