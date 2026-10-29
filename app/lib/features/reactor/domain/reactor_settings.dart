/// Reactor configuration: the subset of state that survives restarts and is pushed to the
/// device. Pure data + validation, so it is fully testable without Flutter or BLE.
library;

import '../../../core/protocol/arc_protocol.dart';
import 'power_model.dart';

class ReactorSettings {
  const ReactorSettings({
    required this.ledCount,
    required this.brightness,
    required this.speed,
    required this.mode,
    this.deviceId,
    this.deviceName,
    this.customColor,
    this.autoReconnect = true,
    this.lastUpdated,
  });

  /// Conservative defaults: a small ring at modest brightness draws ~600 mA.
  static const ReactorSettings defaults = ReactorSettings(
    ledCount: 24,
    brightness: 90,
    speed: 128,
    mode: ArcMode.standby,
  );

  final int ledCount;
  final int brightness;

  /// 0..255 animation speed, mapped by the firmware to frame pacing.
  final int speed;

  final ArcMode mode;
  final String? deviceId;
  final String? deviceName;

  /// 24-bit RGB for [ArcMode.custom], null otherwise.
  final int? customColor;

  final bool autoReconnect;
  final DateTime? lastUpdated;

  PowerEstimate get powerEstimate =>
      PowerModel.standard.estimate(ledCount: ledCount, brightness: brightness);

  ReactorSettings copyWith({
    int? ledCount,
    int? brightness,
    int? speed,
    ArcMode? mode,
    String? deviceId,
    String? deviceName,
    int? customColor,
    bool? autoReconnect,
    DateTime? lastUpdated,
  }) {
    return ReactorSettings(
      ledCount: ledCount ?? this.ledCount,
      brightness: brightness ?? this.brightness,
      speed: speed ?? this.speed,
      mode: mode ?? this.mode,
      deviceId: deviceId ?? this.deviceId,
      deviceName: deviceName ?? this.deviceName,
      customColor: customColor ?? this.customColor,
      autoReconnect: autoReconnect ?? this.autoReconnect,
      lastUpdated: lastUpdated ?? this.lastUpdated,
    );
  }

  /// Human-readable problems; empty means the settings may be sent to hardware.
  List<String> validate() {
    final problems = <String>[];
    if (ledCount < 1) problems.add('LED count must be at least 1.');
    if (ledCount > kMaxLeds) {
      problems.add('LED count cannot exceed $kMaxLeds.');
    }
    if (brightness < 0 || brightness > 255) {
      problems.add('Brightness must be between 0 and 255.');
    }
    if (brightness > PowerModel.standard.maxBrightness) {
      problems.add(
        'Brightness $brightness exceeds the safe cap of '
        '${PowerModel.standard.maxBrightness}.',
      );
    }
    final estimate = powerEstimate;
    if (!estimate.bySafeBudget) {
      problems.add(
        'Estimated ${estimate.milliamps.round()} mA exceeds the '
        '${PowerModel.standard.maxCurrentMilliamps.round()} mA budget.',
      );
    }
    if (speed < 0 || speed > 255) {
      problems.add('Speed must be between 0 and 255.');
    }
    return problems;
  }

  bool get isValid => validate().isEmpty;

  Map<String, dynamic> toJson() => {
        'ledCount': ledCount,
        'brightness': brightness,
        'speed': speed,
        'mode': mode.id,
        'deviceId': deviceId,
        'deviceName': deviceName,
        'customColor': customColor,
        'autoReconnect': autoReconnect,
        'lastUpdated': lastUpdated?.toIso8601String(),
      };

  /// Tolerant of missing or legacy keys — a partial map yields a valid configuration.
  factory ReactorSettings.fromJson(Map<String, dynamic> json) {
    return ReactorSettings(
      ledCount: (json['ledCount'] as num?)?.toInt() ?? defaults.ledCount,
      brightness: (json['brightness'] as num?)?.toInt() ?? defaults.brightness,
      speed: (json['speed'] as num?)?.toInt() ?? defaults.speed,
      mode: ArcMode.fromId((json['mode'] as num?)?.toInt() ?? 0),
      deviceId: json['deviceId'] as String?,
      deviceName: json['deviceName'] as String?,
      customColor: (json['customColor'] as num?)?.toInt(),
      autoReconnect: json['autoReconnect'] as bool? ?? true,
      lastUpdated: json['lastUpdated'] is String
          ? DateTime.tryParse(json['lastUpdated'] as String)
          : null,
    );
  }

  @override
  String toString() =>
      'ReactorSettings(leds: $ledCount, brightness: $brightness, mode: ${mode.name})';
}
