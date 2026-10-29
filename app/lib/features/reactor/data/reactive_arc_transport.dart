import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import '../../../core/protocol/arc_protocol.dart';
import 'arc_ble_transport.dart';

/// Production BLE transport backed by flutter_reactive_ble.
///
/// Responsibilities kept deliberately narrow: scan, connect, subscribe, write, decode.
/// All arbitration lives in the state machine and all encoding in [ArcProtocol], so this
/// class has no protocol logic of its own beyond byte plumbing.
class ReactiveArcTransport implements ArcBleTransport {
  ReactiveArcTransport({FlutterReactiveBle? ble, this.reconnectDelays = _defaultDelays})
      : _ble = ble ?? FlutterReactiveBle();

  final FlutterReactiveBle _ble;

  /// Exponential backoff for automatic reconnection (spec §8: never an infinite hot loop).
  static const List<Duration> _defaultDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 30),
  ];
  final List<Duration> reconnectDelays;

  final _linkController = StreamController<BleLinkState>.broadcast();
  final _statusController = StreamController<ArcStatus>.broadcast();

  StreamSubscription<DiscoveredDevice>? _scanSubscription;
  StreamSubscription<ConnectionStateUpdate>? _connectionSubscription;
  StreamSubscription<List<int>>? _statusSubscription;

  String? _deviceId;
  int _reconnectAttempt = 0;
  bool _disposed = false;
  bool _intentionalDisconnect = false;
  Timer? _reconnectTimer;

  @override
  Stream<BleLinkState> get linkStates => _linkController.stream;

  @override
  Stream<ArcStatus> get statuses => _statusController.stream;

  @override
  String? get connectedDeviceId => _deviceId;

  @override
  Future<List<ArcDevice>> scan({Duration timeout = const Duration(seconds: 8)}) async {
    final found = <String, ArcDevice>{};
    _scanSubscription?.cancel();
    final completer = Completer<void>();

    // Scan unfiltered by name: the reactor's advertised name is user-configurable, so we
    // identify it by the presence of our 128-bit service UUID instead.
    _scanSubscription = _ble.scanForDevices(
      withServices: [Uuid.parse(kServiceUuid)],
      scanMode: ScanMode.lowLatency,
    ).listen(
      (device) {
        found[device.id] = ArcDevice(
          id: device.id,
          name: device.name.isEmpty ? 'Arc Reactor' : device.name,
          rssi: device.rssi,
        );
      },
      onError: (Object error) {
        if (!completer.isCompleted) {
          completer.completeError(BleException('scan_failed', error.toString()));
        }
      },
    );

    final timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete();
    });

    try {
      await completer.future;
    } on BleException {
      rethrow;
    } finally {
      timer.cancel();
      await _scanSubscription?.cancel();
      _scanSubscription = null;
    }

    if (!completer.isCompleted && completer.isCompleted == false) {
      return found.values.toList();
    }
    return found.values.toList();
  }

  @override
  Future<void> connect(String deviceId) async {
    _deviceId = deviceId;
    _intentionalDisconnect = false;
    _reconnectAttempt = 0;
    _linkController.add(BleLinkState.connecting);
    await _openConnection(deviceId);
  }

  Future<void> _openConnection(String deviceId) async {
    await _connectionSubscription?.cancel();

    final completer = Completer<void>();
    _connectionSubscription = _ble
        .connectToDevice(
          id: deviceId,
          connectionTimeout: const Duration(seconds: 12),
        )
        .listen(
      (update) async {
        switch (update.connectionState) {
          case DeviceConnectionState.connected:
            _linkController.add(BleLinkState.connected);
            _reconnectAttempt = 0;
            await _subscribeStatus(deviceId);
            if (!completer.isCompleted) completer.complete();
          case DeviceConnectionState.disconnected:
            await _statusSubscription?.cancel();
            _statusSubscription = null;
            _linkController.add(BleLinkState.disconnected);
            if (!completer.isCompleted) {
              completer.completeError(
                const BleException('connection_lost', 'device disconnected'),
              );
            }
            _scheduleReconnect();
          case DeviceConnectionState.connecting:
          case DeviceConnectionState.disconnecting:
            // Transient platform states: the explicit link events above already cover
            // what the UI needs to show.
            break;
        }
      },
      onError: (Object error) {
        _linkController.add(BleLinkState.failed);
        if (!completer.isCompleted) {
          completer.completeError(BleException('connect_failed', error.toString()));
        }
        _scheduleReconnect();
      },
    );

    return completer.future;
  }

  /// Resolves the qualified characteristic handle the plugin's APIs require.
  QualifiedCharacteristic _characteristic(String characteristicUuid) {
    final id = _deviceId;
    if (id == null) throw const BleException('not_connected');
    return QualifiedCharacteristic(
      serviceId: Uuid.parse(kServiceUuid),
      characteristicId: Uuid.parse(characteristicUuid),
      deviceId: id,
    );
  }

  Future<void> _subscribeStatus(String deviceId) async {
    await _statusSubscription?.cancel();
    final characteristic = QualifiedCharacteristic(
      serviceId: Uuid.parse(kServiceUuid),
      characteristicId: Uuid.parse(kStatusUuid),
      deviceId: deviceId,
    );
    _statusSubscription =
        _ble.subscribeToCharacteristic(characteristic).listen((bytes) {
      final status = ArcStatus.tryParseStatus(bytes);
      // A malformed notification is dropped, never allowed to kill the stream.
      if (status != null) _statusController.add(status);
    });
  }

  /// Backoff reconnection, capped. Stopped by an intentional disconnect or dispose.
  void _scheduleReconnect() {
    if (_disposed || _intentionalDisconnect || _deviceId == null) return;
    if (_reconnectAttempt >= reconnectDelays.length) {
      // Give up after exhausting the ladder; the UI offers a manual retry (§8).
      _linkController.add(BleLinkState.failed);
      return;
    }
    final delay = reconnectDelays[_reconnectAttempt];
    _reconnectAttempt++;
    _linkController.add(BleLinkState.reconnecting);
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () async {
      if (_disposed || _intentionalDisconnect) return;
      final id = _deviceId;
      if (id == null) return;
      try {
        await _openConnection(id);
      } catch (_) {
        _scheduleReconnect();
      }
    });
  }

  @override
  Future<void> disconnect() async {
    _intentionalDisconnect = true;
    _reconnectTimer?.cancel();
    await _statusSubscription?.cancel();
    _statusSubscription = null;
    await _connectionSubscription?.cancel();
    _linkController.add(BleLinkState.disconnected);
  }

  @override
  Future<void> send(ArcFrame frame) async {
    try {
      await _ble.writeCharacteristicWithResponse(
        _characteristic(kControlUuid),
        value: Uint8List.fromList(frame.toBytes()),
      );
    } on BleException {
      rethrow;
    } catch (error) {
      throw BleException('write_failed', error.toString());
    }
  }

  @override
  Future<ArcConfig> readConfig() async {
    try {
      final bytes = await _ble.readCharacteristic(_characteristic(kConfigUuid));
      final config = ArcConfig.tryParse(bytes);
      if (config == null) {
        throw const BleException('invalid_config', 'device returned unusable config');
      }
      return config;
    } on BleException {
      rethrow;
    } catch (error) {
      throw BleException('read_failed', error.toString());
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _reconnectTimer?.cancel();
    await _scanSubscription?.cancel();
    await _statusSubscription?.cancel();
    await _connectionSubscription?.cancel();
    await _linkController.close();
    await _statusController.close();
  }
}
