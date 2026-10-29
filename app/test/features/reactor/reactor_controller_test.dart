import 'package:flutter_test/flutter_test.dart';
import 'package:jarvis_arc/core/protocol/arc_protocol.dart';
import 'package:jarvis_arc/features/assistant/assistant_state_machine.dart';
import 'package:jarvis_arc/features/reactor/application/reactor_controller.dart';
import 'package:jarvis_arc/features/reactor/data/arc_ble_transport.dart';
import 'package:jarvis_arc/features/reactor/domain/reactor_settings.dart';

import '../../support/fake_arc_transport.dart';

void main() {
  late FakeArcTransport transport;
  late AssistantStateMachine machine;
  late ReactorController controller;

  ReactorController build({FakeArcTransport? withTransport, DateTime? clock}) {
    transport = withTransport ?? FakeArcTransport();
    machine = AssistantStateMachine(now: () => clock ?? DateTime(2026, 1, 1, 12));
    controller = ReactorController(
      transport: transport,
      machine: machine,
      settings: ReactorSettings.defaults,
    );
    return controller;
  }

  tearDown(() async {
    controller.dispose();
    await transport.dispose();
  });

  group('offline behaviour', () {
    test('starts disconnected with no network involvement', () {
      build();
      expect(controller.state.link, LinkStatus.disconnected);
      expect(controller.state.isConnected, isFalse);
      expect(controller.state.lastError, isNull);
    });

    test('mode changes are accepted while disconnected but not transmitted', () async {
      build();
      await controller.setMode(ArcMode.thinking);
      // Local preview updates (offline LED preview works)…
      expect(controller.state.mode, ArcMode.thinking);
      // …but nothing was written because there is no link.
      expect(transport.sent, isEmpty);
    });

    test('settings push is a no-op when disconnected', () async {
      build();
      await controller.applySettings(
        ReactorSettings.defaults.copyWith(ledCount: 16, brightness: 60),
      );
      expect(transport.sent, isEmpty);
      expect(controller.state.settings.ledCount, 16);
    });
  });

  group('scan and connect', () {
    test('scan returns discovered reactors', () async {
      build();
      final results = await controller.scan();
      expect(results, hasLength(1));
      expect(results.single.name, 'Arc Reactor');
      expect(controller.state.isScanning, isFalse);
    });

    test('scan failure is surfaced as an error, not swallowed', () async {
      build(withTransport: FakeArcTransport(failScan: true));
      await expectLater(controller.scan(), throwsA(isA<BleException>()));
      expect(controller.state.lastError, 'scan_failed');
    });

    test('connect pushes the full configuration in a safe order', () async {
      build();
      await controller.scan();
      await controller.connect(transport.scanResults.first);

      expect(controller.state.link, LinkStatus.connected);
      expect(controller.state.deviceName, 'Arc Reactor');

      // SET_LED_COUNT, SET_BRIGHTNESS, SET_SPEED, (color), SET_MODE, SAVE_CONFIG
      final commands = transport.sent.map((f) => f.command).toList();
      expect(commands.first, ArcCommand.setLedCount);
      expect(commands, contains(ArcCommand.setBrightness));
      expect(commands, contains(ArcCommand.setSpeed));
      expect(commands, contains(ArcCommand.setMode));
      expect(commands.last, ArcCommand.saveConfig);
    });

    test('sequence numbers increase and are non-zero', () async {
      build();
      await controller.scan();
      await controller.connect(transport.scanResults.first);
      final sequences = transport.sent.map((f) => f.sequence).toList();
      expect(sequences.first, 1);
      for (var i = 1; i < sequences.length; i++) {
        expect(sequences[i], greaterThan(sequences[i - 1]));
      }
    });

    test('connect failure leaves an explicit error state', () async {
      build(withTransport: FakeArcTransport(failConnect: true));
      await controller.connect(
        const ArcDevice(id: 'x', name: 'Arc Reactor'),
      );
      expect(controller.state.link, LinkStatus.error);
      expect(controller.state.lastError, 'connect_failed');
    });
  });

  group('command writes', () {
    Future<void> connectController() async {
      await controller.scan();
      await controller.connect(transport.scanResults.first);
      transport.sent.clear(); // ignore the initial config push
    }

    test('setMode writes SET_MODE with the right byte', () async {
      build();
      await connectController();

      await controller.setMode(ArcMode.thinking);
      expect(transport.sent, hasLength(1));
      final frame = transport.sent.single;
      expect(frame.command, ArcCommand.setMode);
      expect(frame.mode, ArcMode.thinking);
      // wire: [version, command, seq, modeId]
      final bytes = frame.toBytes();
      expect(bytes[0], kProtocolVersion);
      expect(bytes[3], ArcMode.thinking.id);
    });

    test('identical modes are deduplicated', () async {
      build();
      await connectController();

      await controller.setMode(ArcMode.speaking);
      await controller.setMode(ArcMode.speaking);
      // Listening outranks speaking, so the second call resolves to listening once —
      // but a repeat of the SAME resolved mode must not be written again.
      final countAfterFirst = transport.sent.length;
      await controller.setMode(transport.sent.last.mode!);
      expect(transport.sent.length, countAfterFirst);
    });

    test('brightness is clamped to 0..255', () async {
      build();
      await connectController();

      await controller.setBrightness(9999);
      expect(transport.sent.last.brightness, 255);
      await controller.setBrightness(-5);
      expect(transport.sent.last.brightness, 0);
    });

    test('led count is clamped to at least one', () async {
      build();
      await connectController();

      await controller.setLedCount(0);
      expect(controller.state.settings.ledCount, 1);
      expect(transport.sent.last.ledCount, 1);
    });

    test('unsafe settings are rejected before any write', () async {
      build();
      await connectController();

      final unsafe = ReactorSettings.defaults.copyWith(ledCount: 300, brightness: 255);
      await controller.applySettings(unsafe);
      expect(transport.sent, isEmpty, reason: 'nothing may be sent');
      expect(controller.state.lastError, isNotNull);
    });
  });

  group('state machine integration', () {
    test('machine decision is mirrored to the device', () async {
      build();
      await controller.scan();
      await controller.connect(transport.scanResults.first);
      transport.sent.clear();

      machine.trigger(StateTrigger.voiceStart);
      await controller.syncMachineToDevice();

      expect(transport.sent.single.mode, ArcMode.listening);
      expect(controller.state.mode, ArcMode.listening);
    });

    test('disconnect flips the UI to disconnected without throwing', () async {
      build();
      await controller.scan();
      await controller.connect(transport.scanResults.first);
      await controller.disconnect();
      expect(controller.state.link, LinkStatus.disconnected);
      expect(machine.isBleLinkDown, isTrue);
    });
  });
}
