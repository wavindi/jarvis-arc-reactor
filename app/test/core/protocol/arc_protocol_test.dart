import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jarvis_arc/core/protocol/arc_protocol.dart';

void main() {
  group('ArcFrame serialisation', () {
    test('header is version, command, sequence', () {
      final frame = ArcFrame.getStatus(sequence: 42);
      expect(frame.toBytes(), Uint8List.fromList([1, 0x07, 42]));
    });

    test('setMode encodes the mode id', () {
      final bytes = ArcFrame.setMode(ArcMode.thinking, sequence: 0).toBytes();
      expect(bytes, Uint8List.fromList([1, 0x01, 0, 0x02]));
    });

    test('setColor clamps channels to 0..255', () {
      final bytes = ArcFrame.setColor(300, -5, 128, sequence: 1).toBytes();
      expect(bytes[3], 255);
      expect(bytes[4], 0);
      expect(bytes[5], 128);
    });

    test('setLedCount is little-endian', () {
      final bytes = ArcFrame.setLedCount(300, sequence: 2).toBytes();
      expect(bytes[3], 300 & 0xFF);
      expect(bytes[4], 300 >> 8);
    });

    test('setLedCount round-trips through the firmware decoder shape', () {
      const count = 200;
      final bytes = ArcFrame.setLedCount(count, sequence: 3).toBytes();
      final decoded = bytes[3] | (bytes[4] << 8);
      expect(decoded, count);
    });

    test('setPowerLimit is little-endian', () {
      final bytes = ArcFrame.setPowerLimit(1500, sequence: 4).toBytes();
      expect(bytes[3], 1500 & 0xFF);
      expect(bytes[4], 1500 >> 8);
    });

    test('payloads never exceed the 20-byte packet budget', () {
      final frames = [
        ArcFrame.setMode(ArcMode.custom, sequence: 0),
        ArcFrame.setColor(1, 2, 3, sequence: 1),
        ArcFrame.setBrightness(10, sequence: 2),
        ArcFrame.setSpeed(10, sequence: 3),
        ArcFrame.setLedCount(256, sequence: 4),
        ArcFrame.stopAnimation(sequence: 5),
        ArcFrame.getStatus(sequence: 6),
        ArcFrame.saveConfig(sequence: 7),
        ArcFrame.ping(sequence: 8),
        ArcFrame.setPowerLimit(900, sequence: 9),
        ArcFrame.resetConfig(sequence: 10),
      ];
      for (final frame in frames) {
        expect(frame.toBytes().length, lessThanOrEqualTo(kMaxPacketSize));
      }
    });

    test('oversized payload is rejected at construction', () {
      expect(
        () => ArcFrame(
          command: ArcCommand.setColor,
          sequence: 0,
          payload: List<int>.filled(kPayloadSize + 1, 0),
        ),
        throwsArgumentError,
      );
    });

    test('sequence byte wraps at 255', () {
      final counter = SequenceCounter();
      for (var i = 0; i < 255; i++) {
        counter.next();
      }
      expect(counter.next(), 255);
      expect(counter.next(), 0);
    });
  });

  group('ArcStatus parsing', () {
    test('parses a full status block', () {
      // powerMilliamps little-endian: 0x05DC = 1500 mA
      final bytes = [1, 0x80, 7, 0x01, 120, 90, 30, 0, 0xDC, 0x05, 0, 1];
      final status = ArcStatus.tryParseStatus(bytes);
      expect(status, isNotNull);
      expect(status!.sequence, 7);
      expect(status.mode, ArcMode.listening);
      expect(status.brightness, 120);
      expect(status.speed, 90);
      expect(status.ledCount, 30);
      expect(status.powerMilliamps, 1500);
      expect(status.error, ArcError.none);
      expect(status.protocolVersion, 1);
      expect(status.isError, isFalse);
    });

    test('rejects short payloads', () {
      expect(ArcStatus.tryParseStatus([1, 0x80, 0, 0]), isNull);
    });

    test('rejects a mismatched protocol version', () {
      final bytes = [2, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2];
      expect(ArcStatus.tryParseStatus(bytes), isNull);
    });

    test('surfaces firmware error codes', () {
      final bytes = [1, 0x80, 0, 0, 128, 128, 24, 0, 0, 0, 0x05, 1];
      final status = ArcStatus.tryParseStatus(bytes)!;
      expect(status.error, ArcError.unsafeBrightness);
      expect(status.isError, isTrue);
      expect(status.error.message, contains('safety cap'));
    });
  });

  group('ArcReply parsing', () {
    test('parses ACK', () {
      final reply = ArcReply.tryParse([1, 0x81, 9, 0])!;
      expect(reply.messageType, ArcMessageType.ack);
      expect(reply.sequence, 9);
      expect(reply.isSuccess, isTrue);
    });

    test('parses NAK with error code', () {
      final reply = ArcReply.tryParse([1, 0x82, 11, 0x06])!;
      expect(reply.messageType, ArcMessageType.nak);
      expect(reply.error, ArcError.ledCountRange);
      expect(reply.isSuccess, isFalse);
    });

    test('parses PONG tag', () {
      final reply = ArcReply.tryParse([1, 0x83, 5, 0x5C])!;
      expect(reply.messageType, ArcMessageType.pong);
      expect(reply.pongTag, 0x5C);
    });

    test('rejects unknown message types', () {
      expect(ArcReply.tryParse([1, 0x42, 0, 0]), isNull);
    });
  });

  group('mode arbitration', () {
    test('priority ordering matches the firmware table', () {
      expect(ArcMode.error.priority, greaterThan(ArcMode.warning.priority));
      expect(ArcMode.warning.priority, greaterThan(ArcMode.lowBattery.priority));
      expect(ArcMode.listening.priority, greaterThan(ArcMode.thinking.priority));
      expect(ArcMode.notification.priority, greaterThan(ArcMode.standby.priority));
      expect(ArcMode.offline.priority, greaterThan(ArcMode.standby.priority));
    });

    test('temporary modes are flagged and bounded', () {
      expect(ArcMode.notification.isTemporary, isTrue);
      expect(ArcMode.success.isTemporary, isTrue);
      expect(ArcMode.error.isTemporary, isTrue);
      expect(ArcMode.listening.isTemporary, isFalse);
      expect(ArcMode.notification.temporaryDuration.inMilliseconds, 900);
      expect(ArcMode.listening.temporaryDuration, Duration.zero);
    });

    test('mode ids match the wire protocol', () {
      expect(ArcMode.standby.id, 0x00);
      expect(ArcMode.listening.id, 0x01);
      expect(ArcMode.thinking.id, 0x02);
      expect(ArcMode.speaking.id, 0x03);
      expect(ArcMode.custom.id, 0x0B);
      expect(ArcMode.fromId(0x0A), ArcMode.offline);
    });
  });

  group('power estimation', () {
    test('matches the firmware formula', () {
      expect(estimateMilliamps(ledCount: 50, brightness: 255), 3000);
      expect(estimateMilliamps(ledCount: 0, brightness: 255), 0);
      // 24 * 60 * 128 / 255 = 722 mA (integer division matches the firmware)
      expect(estimateMilliamps(ledCount: 24, brightness: 128), 722);
    });
  });
}
