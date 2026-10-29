import '../../../core/protocol/arc_protocol.dart';

/// Transport-level BLE contract. Keeping this an interface means the UI, state machine and
/// tests never touch a plugin, and a fake transport can drive the whole app offline.
///
/// Types (`ArcFrame`, `ArcStatus`, `ArcConfig`, `ArcError`, `ArcMode`) all come from
/// [arc_protocol.dart] so there is exactly one definition of the wire format.
abstract class ArcBleTransport {
  /// Emits every connection-state change, including reconnection attempts.
  Stream<BleLinkState> get linkStates;

  /// Emits decoded status notifications from the reactor.
  Stream<ArcStatus> get statuses;

  /// Currently connected device id, or null.
  String? get connectedDeviceId;

  /// Scans for reactors advertising the Arc service. Times out after [timeout].
  Future<List<ArcDevice>> scan({Duration timeout = const Duration(seconds: 8)});

  /// Connects and subscribes to STATUS. Throws [BleException] on failure.
  Future<void> connect(String deviceId);

  Future<void> disconnect();

  /// Writes one command frame to CONTROL. Throws [BleException] if not connected.
  Future<void> send(ArcFrame frame);

  /// Reads the current CONFIGURATION characteristic.
  Future<ArcConfig> readConfig();

  Future<void> dispose();
}

/// Connection states surfaced to the UI. Mirrors `LinkStatus` but includes the transport
/// level detail (connecting vs reconnecting) needed for accurate messages.
enum BleLinkState { disconnected, connecting, connected, reconnecting, failed }

class ArcDevice {
  const ArcDevice({
    required this.id,
    required this.name,
    this.rssi,
    this.protocolVersion,
  });

  final String id;
  final String name;
  final int? rssi;
  final int? protocolVersion;

  @override
  String toString() => 'ArcDevice($name, $id, rssi: $rssi)';
}

class BleException implements Exception {
  const BleException(this.code, [this.detail = '']);

  final String code;
  final String detail;

  @override
  String toString() => 'BleException($code${detail.isEmpty ? '' : ': $detail'})';
}
