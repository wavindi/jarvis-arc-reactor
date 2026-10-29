/// Dart implementation of the Arc Reactor BLE protocol.
///
/// Byte-for-byte compatible with `firmware/src/protocol.cpp`; both are described by
/// `docs/PROTOCOL.md`. Kept dependency-free (no Flutter imports) so it is unit
/// testable with `dart test` / `flutter test`.
library;

import 'dart:typed_data';

/// Protocol version understood by this client.
const int kProtocolVersion = 1;

/// Frames must fit an unnegotiated ATT MTU (23) minus 3 bytes of overhead.
const int kMaxPacketSize = 20;
// 3-byte header: version, command, sequence (docs/PROTOCOL.md §2).
const int kHeaderSize = 3;
const int kPayloadSize = kMaxPacketSize - kHeaderSize;
const int kMaxLeds = 256;
const int kMaxBrightness = 255;

// ---- GATT identifiers (docs/PROTOCOL.md §1) -------------------------------
const String kServiceUuid = 'a5c10001-4a1f-4b8e-9c3d-1e2f3a4b5c60';
const String kControlUuid = 'a5c10002-4a1f-4b8e-9c3d-1e2f3a4b5c60';
const String kStatusUuid = 'a5c10003-4a1f-4b8e-9c3d-1e2f3a4b5c60';
const String kConfigUuid = 'a5c10004-4a1f-4b8e-9c3d-1e2f3a4b5c60';
const String kDeviceName = 'JARVIS-ArcReactor';

/// Commands the central sends to the reactor.
enum ArcCommand {
  setMode(0x01),
  setColor(0x02),
  setBrightness(0x03),
  setSpeed(0x04),
  setLedCount(0x05),
  stopAnimation(0x06),
  getStatus(0x07),
  saveConfig(0x08),
  ping(0x09),
  calibrate(0x0A),
  setPowerLimit(0x0B),
  resetConfig(0x0C);

  const ArcCommand(this.id);
  final int id;

  static ArcCommand? fromId(int id) {
    for (final command in ArcCommand.values) {
      if (command.id == id) return command;
    }
    return null;
  }
}

/// Message types the reactor sends back.
enum ArcMessageType {
  status(0x80),
  ack(0x81),
  nak(0x82),
  pong(0x83);

  const ArcMessageType(this.id);
  final int id;

  static ArcMessageType? fromId(int id) {
    for (final type in ArcMessageType.values) {
      if (type.id == id) return type;
    }
    return null;
  }
}

/// Failure codes reported by the firmware.
enum ArcError {
  none(0x00, 'No error'),
  badVersion(0x01, 'Unsupported protocol version'),
  badCommand(0x02, 'Unknown command'),
  badPayload(0x03, 'Invalid payload'),
  payloadTooLong(0x04, 'Packet exceeded 20 bytes'),
  unsafeBrightness(0x05, 'Brightness above the safety cap'),
  ledCountRange(0x06, 'LED count out of range'),
  powerLimit(0x07, 'Requested draw exceeds the power budget'),
  notSaved(0x08, 'Could not save configuration');

  const ArcError(this.code, this.message);
  final int code;
  final String message;

  static ArcError fromCode(int code) {
    for (final error in ArcError.values) {
      if (error.code == code) return error;
    }
    return ArcError.badPayload;
  }
}

/// Animation states. IDs match the firmware `Mode` enum and `SET_MODE` payload.
enum ArcMode {
  standby(0x00, 'Standby'),
  listening(0x01, 'Listening'),
  thinking(0x02, 'Thinking'),
  speaking(0x03, 'Speaking'),
  notification(0x04, 'Notification'),
  success(0x05, 'Success'),
  warning(0x06, 'Warning'),
  error(0x07, 'Error'),
  charging(0x08, 'Charging'),
  lowBattery(0x09, 'Low battery'),
  offline(0x0A, 'Offline'),
  custom(0x0B, 'Custom');

  const ArcMode(this.id, this.label);
  final int id;
  final String label;

  static ArcMode fromId(int id) {
    for (final mode in ArcMode.values) {
      if (mode.id == id) return mode;
    }
    return ArcMode.standby;
  }

  /// Priority used for arbitration (mirrors `modePriority` in the firmware).
  int get priority => switch (this) {
        ArcMode.error => 70,
        ArcMode.warning => 60,
        ArcMode.lowBattery => 50,
        ArcMode.listening => 40,
        ArcMode.speaking => 35,
        ArcMode.thinking => 30,
        ArcMode.notification => 20,
        ArcMode.success => 15,
        ArcMode.charging => 10,
        ArcMode.custom => 5,
        ArcMode.offline => 4,
        ArcMode.standby => 0,
      };

  /// Temporary modes expire and revert to the previous stable mode.
  bool get isTemporary => switch (this) {
        ArcMode.notification || ArcMode.success || ArcMode.warning || ArcMode.error =>
          true,
        _ => false,
      };

  /// How long a temporary mode holds before reverting.
  Duration get temporaryDuration => switch (this) {
        ArcMode.notification => const Duration(milliseconds: 900),
        ArcMode.success => const Duration(milliseconds: 1400),
        ArcMode.warning => const Duration(milliseconds: 2000),
        ArcMode.error => const Duration(milliseconds: 1800),
        _ => Duration.zero,
      };
}

/// A command frame ready to be written to the CONTROL characteristic.
class ArcFrame {
  ArcFrame({
    required this.command,
    required this.sequence,
    List<int> payload = const [],
    this.version = kProtocolVersion,
  }) : payload = List<int>.unmodifiable(payload) {
    if (this.payload.length > kPayloadSize) {
      throw ArgumentError(
        'Payload of ${this.payload.length} bytes exceeds $kPayloadSize',
      );
    }
  }

  final int version;
  final ArcCommand command;
  final int sequence;
  final List<int> payload;

  /// Serialised bytes. Never pad beyond the real payload: the firmware reads
  /// length from the packet size.
  Uint8List toBytes() {
    final builder = BytesBuilder(copy: false)
      ..addByte(version)
      ..addByte(command.id)
      ..addByte(sequence & 0xFF)
      ..add(payload);
    final bytes = builder.toBytes();
    if (bytes.length > kMaxPacketSize) {
      throw StateError('Frame exceeds $kMaxPacketSize bytes');
    }
    return bytes;
  }

  // ---- Convenience constructors -------------------------------------------

  factory ArcFrame.setMode(ArcMode mode, {required int sequence}) =>
      ArcFrame(command: ArcCommand.setMode, sequence: sequence, payload: [mode.id]);

  factory ArcFrame.setColor(int r, int g, int b, {required int sequence}) => ArcFrame(
        command: ArcCommand.setColor,
        sequence: sequence,
        payload: [_clampByte(r), _clampByte(g), _clampByte(b)],
      );

  factory ArcFrame.setBrightness(int level, {required int sequence}) => ArcFrame(
        command: ArcCommand.setBrightness,
        sequence: sequence,
        payload: [_clampByte(level)],
      );

  factory ArcFrame.setSpeed(int level, {required int sequence}) => ArcFrame(
        command: ArcCommand.setSpeed,
        sequence: sequence,
        payload: [_clampByte(level)],
      );

  /// Encodes the LED count little-endian (matches `readU16` in the firmware).
  factory ArcFrame.setLedCount(int count, {required int sequence}) => ArcFrame(
        command: ArcCommand.setLedCount,
        sequence: sequence,
        payload: [count & 0xFF, (count >> 8) & 0xFF],
      );

  factory ArcFrame.stopAnimation({required int sequence}) =>
      ArcFrame(command: ArcCommand.stopAnimation, sequence: sequence);

  factory ArcFrame.getStatus({required int sequence}) =>
      ArcFrame(command: ArcCommand.getStatus, sequence: sequence);

  factory ArcFrame.saveConfig({required int sequence}) =>
      ArcFrame(command: ArcCommand.saveConfig, sequence: sequence);

  factory ArcFrame.ping({required int sequence, int tag = 0}) => ArcFrame(
        command: ArcCommand.ping,
        sequence: sequence,
        payload: [_clampByte(tag)],
      );

  factory ArcFrame.setPowerLimit(int milliamps, {required int sequence}) => ArcFrame(
        command: ArcCommand.setPowerLimit,
        sequence: sequence,
        payload: [milliamps & 0xFF, (milliamps >> 8) & 0xFF],
      );

  factory ArcFrame.resetConfig({required int sequence}) =>
      ArcFrame(command: ArcCommand.resetConfig, sequence: sequence);

  static int _clampByte(int value) => value.clamp(0, kMaxBrightness);

  // ---- Payload accessors --------------------------------------------------
  // Convenience readers so callers (and tests) never hand-index payload bytes.

  /// Mode carried by a SET_MODE frame, else null.
  ArcMode? get mode => command == ArcCommand.setMode && payload.isNotEmpty
      ? ArcMode.fromId(payload[0])
      : null;

  /// Brightness carried by a SET_BRIGHTNESS frame, else null.
  int? get brightness =>
      command == ArcCommand.setBrightness && payload.isNotEmpty ? payload[0] : null;

  /// Speed carried by a SET_SPEED frame, else null.
  int? get speed => command == ArcCommand.setSpeed && payload.isNotEmpty ? payload[0] : null;

  /// LED count carried by a SET_LED_COUNT frame (little-endian), else null.
  int? get ledCount => command == ArcCommand.setLedCount && payload.length >= 2
      ? payload[0] | (payload[1] << 8)
      : null;

  /// RGB carried by a SET_COLOR frame, else null.
  ({int r, int g, int b})? get color => command == ArcCommand.setColor && payload.length >= 3
      ? (r: payload[0], g: payload[1], b: payload[2])
      : null;

  @override
  String toString() =>
      'ArcFrame(${command.name}, seq: $sequence, payload: $payload)';
}

/// A parsed message from the STATUS characteristic.
class ArcStatus {
  const ArcStatus({
    required this.messageType,
    required this.sequence,
    required this.mode,
    required this.brightness,
    required this.speed,
    required this.ledCount,
    required this.powerMilliamps,
    required this.error,
    required this.protocolVersion,
  });

  final ArcMessageType messageType;
  final int sequence;
  final ArcMode mode;
  final int brightness;
  final int speed;
  final int ledCount;
  final int powerMilliamps;
  final ArcError error;
  final int protocolVersion;

  bool get isError => error != ArcError.none;

  /// Parses a STATUS block (12 bytes). Returns null when the payload is too
  /// short or reports a version this client cannot trust.
  static ArcStatus? tryParseStatus(List<int> bytes) {
    if (bytes.length < 12) return null;
    if (bytes[0] != kProtocolVersion) return null;
    return ArcStatus(
      messageType: ArcMessageType.status,
      sequence: bytes[2],
      mode: ArcMode.fromId(bytes[3]),
      brightness: bytes[4],
      speed: bytes[5],
      ledCount: bytes[6] | (bytes[7] << 8),
      powerMilliamps: bytes[8] | (bytes[9] << 8),
      error: ArcError.fromCode(bytes[10]),
      protocolVersion: bytes[11],
    );
  }
}

/// ACK / NAK / PONG — the compact 4-byte replies.
class ArcReply {
  const ArcReply({
    required this.messageType,
    required this.sequence,
    this.error = ArcError.none,
    this.pongTag,
  });

  final ArcMessageType messageType;
  final int sequence;
  final ArcError error;
  final int? pongTag;

  bool get isSuccess => messageType != ArcMessageType.nak;

  /// Parses any peripheral reply. STATUS frames are returned as [ArcReply] too so
  /// one stream handler can route both; use [ArcStatus.tryParseStatus] for detail.
  static ArcReply? tryParse(List<int> bytes) {
    if (bytes.length < 4) return null;
    final type = ArcMessageType.fromId(bytes[1]);
    if (type == null) return null;
    final sequence = bytes[2];
    return switch (type) {
      ArcMessageType.nak => ArcReply(
          messageType: type,
          sequence: sequence,
          error: ArcError.fromCode(bytes[3]),
        ),
      ArcMessageType.pong => ArcReply(
          messageType: type,
          sequence: sequence,
          pongTag: bytes[3],
        ),
      _ => ArcReply(messageType: type, sequence: sequence),
    };
  }
}

/// Monotonic sequence counter (wraps at 255).
class SequenceCounter {
  int _value = 0;

  int next() {
    final current = _value;
    _value = (_value + 1) & 0xFF;
    return current;
  }

  int get current => _value;
}

/// Worst-case current draw for a configuration, matching the firmware model.
int estimateMilliamps({required int ledCount, required int brightness}) =>
    (ledCount * 60 * brightness) ~/ 255;

/// Decoded CONFIGURATION characteristic (docs/PROTOCOL.md §6).
///
/// The device reports its persisted state so the app can adopt whatever is actually on the
/// hardware instead of trusting its own cache.
class ArcConfig {
  const ArcConfig({
    required this.protocolVersion,
    required this.ledCount,
    required this.brightness,
    required this.speed,
    required this.mode,
    this.powerLimitMilliamps,
    this.saved = true,
  });

  final int protocolVersion;
  final int ledCount;
  final int brightness;
  final int speed;
  final ArcMode mode;

  /// Device-enforced current budget, when the firmware reports one.
  final int? powerLimitMilliamps;

  /// Whether these values are already persisted in NVS.
  final bool saved;

  /// Parses CONFIG bytes. Returns null when the payload is unusable so callers keep their
  /// existing settings rather than adopting garbage.
  static ArcConfig? tryParse(List<int> bytes) {
    if (bytes.length < 6) return null;
    if (bytes[0] != kProtocolVersion) return null;
    return ArcConfig(
      protocolVersion: bytes[0],
      ledCount: bytes[1] | (bytes[2] << 8),
      brightness: bytes[3],
      speed: bytes[4],
      mode: ArcMode.fromId(bytes[5]),
      powerLimitMilliamps:
          bytes.length >= 8 ? bytes[6] | (bytes[7] << 8) : null,
    );
  }

  @override
  String toString() =>
      'ArcConfig(leds: $ledCount, brightness: $brightness, speed: $speed, mode: ${mode.name})';
}
