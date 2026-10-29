import 'dart:async';

import 'package:battery_plus/battery_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

/// Module F: local phone signals that drive reactor feedback.
///
/// Scope is deliberately narrow and permission-free: battery, charging and connectivity.
/// Notification content is **not** read (that needs NotificationListenerService and a
/// special user grant), music and call state are **not** read (they need extra permissions
/// and are unreliable across OEMs). See docs/ANDROID-PLATFORM.md for what would be needed
/// to add them.
class PhoneEvents {
  PhoneEvents({Battery? battery, Connectivity? connectivity})
      : _battery = battery ?? Battery(),
        _connectivity = connectivity ?? Connectivity();

  final Battery _battery;
  final Connectivity _connectivity;

  final _batteryController = StreamController<PhoneBatteryState>.broadcast();
  final _onlineController = StreamController<bool>.broadcast();

  StreamSubscription<BatteryState>? _batterySub;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  /// Battery level + charging state.
  Stream<PhoneBatteryState> get battery => _batteryController.stream;

  /// Internet reachability as reported by the OS.
  Stream<bool> get online => _onlineController.stream;

  PhoneBatteryState? _lastBattery;
  PhoneBatteryState? get lastBattery => _lastBattery;

  /// Starts monitoring. Safe to call once per app lifetime.
  Future<void> start() async {
    try {
      final level = await _battery.batteryLevel;
      _emitBattery(level, await _chargingState());
    } catch (_) {
      // Battery API unavailable: the UI keeps its last value rather than showing a lie.
    }

    _batterySub ??= _battery.onBatteryStateChanged.listen((state) async {
      try {
        final level = await _battery.batteryLevel;
        _emitBattery(level, state);
      } catch (_) {
        // Ignore transient platform errors.
      }
    });

    _connectivitySub ??= _connectivity.onConnectivityChanged.listen((results) {
      _onlineController.add(_hasInternet(results));
    });

    try {
      final results = await _connectivity.checkConnectivity();
      _onlineController.add(_hasInternet(results));
    } catch (_) {
      _onlineController.add(false);
    }
  }

  Future<BatteryState> _chargingState() async {
    // battery_plus exposes state only via the stream; treat "full/charging" as charging.
    try {
      return await _battery.batteryState;
    } catch (_) {
      return BatteryState.unknown;
    }
  }

  void _emitBattery(int level, BatteryState state) {
    final value = PhoneBatteryState(
      level: level,
      isCharging: state == BatteryState.charging || state == BatteryState.full,
      isLow: level <= 15,
    );
    _lastBattery = value;
    _batteryController.add(value);
  }

  /// Any non-none result counts as reachable; Wi-Fi or mobile both qualify.
  static bool _hasInternet(List<ConnectivityResult> results) =>
      results.any((r) => r != ConnectivityResult.none);

  Future<void> dispose() async {
    await _batterySub?.cancel();
    await _connectivitySub?.cancel();
    await _batteryController.close();
    await _onlineController.close();
  }
}

class PhoneBatteryState {
  const PhoneBatteryState({
    required this.level,
    required this.isCharging,
    required this.isLow,
  });

  final int level;
  final bool isCharging;
  final bool isLow;

  @override
  String toString() => 'PhoneBatteryState($level%, charging: $isCharging)';
}
