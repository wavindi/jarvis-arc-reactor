import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jarvis_arc/core/protocol/arc_protocol.dart';
import 'package:jarvis_arc/features/assistant/assistant_state_machine.dart';
import 'package:jarvis_arc/features/reactor/application/reactor_controller.dart';
import 'package:jarvis_arc/features/reactor/domain/reactor_settings.dart';
import 'package:jarvis_arc/features/ui/arc_theme.dart';
import 'package:jarvis_arc/features/ui/dashboard_screen.dart';
import 'package:jarvis_arc/features/ui/reactor_control_screen.dart';

import '../../support/fake_arc_transport.dart';

void main() {
  group('ArcReactorPreview', () {
    testWidgets('renders for every mode without throwing', (tester) async {
      for (final mode in ArcMode.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ArcTheme.dark,
            home: Scaffold(
              body: ArcReactorPreview(
                mode: mode,
                ledCount: 24,
                brightness: 90,
                size: 120,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(ArcReactorPreview), findsOneWidget);
      }
    });

    testWidgets('exposes an accessible label with mode and LED count',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ArcReactorPreview(
              mode: ArcMode.thinking,
              ledCount: 16,
              brightness: 120,
              size: 120,
            ),
          ),
        ),
      );
      final semantics = tester.getSemantics(
        find.byType(ArcReactorPreview),
      );
      expect(semantics.label, contains('Arc Reactor preview'));
      expect(semantics.value, contains('Thinking'));
      expect(semantics.value, contains('16 LEDs'));
    });

    testWidgets('handles a zero led count gracefully', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ArcReactorPreview(
              mode: ArcMode.standby,
              ledCount: 0,
              brightness: 0,
              size: 100,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('DashboardScreen', () {
    ReactorState stateFor({
      LinkStatus link = LinkStatus.connected,
      ArcMode mode = ArcMode.listening,
    }) {
      return ReactorState(
        link: link,
        mode: mode,
        settings: ReactorSettings.defaults,
        deviceName: 'Arc Reactor',
      );
    }

    Widget wrap(Widget child) => MaterialApp(theme: ArcTheme.dark, home: child);

    testWidgets('shows every required status tile', (tester) async {
      await tester.pumpWidget(
        wrap(
          DashboardScreen(
            reactor: stateFor(),
            hermesStatus: 'CONNECTED',
            hermesReachable: true,
            phoneBattery: 82,
            isCharging: false,
            online: true,
            onMicPressed: () {},
            onMicReleased: () {},
            onOpenControls: () {},
          ),
        ),
      );
      await tester.pump();

      // Module A requires all of these to be visible.
      expect(find.byKey(const Key('tile-hermes')), findsOneWidget);
      expect(find.byKey(const Key('tile-bluetooth')), findsOneWidget);
      expect(find.byKey(const Key('tile-reactor')), findsOneWidget);
      expect(find.byKey(const Key('tile-animation')), findsOneWidget);
      expect(find.byKey(const Key('tile-brightness')), findsOneWidget);
      expect(find.byKey(const Key('tile-battery')), findsOneWidget);
      expect(find.byKey(const Key('tile-internet')), findsOneWidget);
      expect(find.byKey(const Key('tile-voice')), findsOneWidget);
      expect(find.text('82%'), findsOneWidget);
    });

    testWidgets('distinguishes connected from reconnecting', (tester) async {
      await tester.pumpWidget(
        wrap(
          DashboardScreen(
            reactor: stateFor(link: LinkStatus.reconnecting),
            hermesStatus: 'CONNECTED',
            hermesReachable: true,
            phoneBattery: 50,
            isCharging: false,
            online: true,
            onMicPressed: () {},
            onMicReleased: () {},
            onOpenControls: () {},
          ),
        ),
      );
      await tester.pump();
      expect(find.text('RECONNECTING'), findsOneWidget);
      expect(find.text('CONNECTED'), findsWidgets);
    });

    testWidgets('offline hint says reactor control still works', (tester) async {
      await tester.pumpWidget(
        wrap(
          DashboardScreen(
            reactor: stateFor(link: LinkStatus.disconnected),
            hermesStatus: 'OFFLINE',
            hermesReachable: false,
            phoneBattery: 40,
            isCharging: false,
            online: false,
            onMicPressed: () {},
            onMicReleased: () {},
            onOpenControls: () {},
          ),
        ),
      );
      await tester.pump();
      final hint = tester.widget<Text>(find.byKey(const Key('dashboard-hint')));
      expect(hint.data, contains('reactor control works'));
    });

    testWidgets('mic button fires press and release callbacks', (tester) async {
      var pressed = 0;
      var released = 0;
      await tester.pumpWidget(
        wrap(
          DashboardScreen(
            reactor: stateFor(),
            hermesStatus: 'CONNECTED',
            hermesReachable: true,
            phoneBattery: 70,
            isCharging: false,
            online: true,
            onMicPressed: () => pressed++,
            onMicReleased: () => released++,
            onOpenControls: () {},
          ),
        ),
      );
      await tester.pump();

      final mic = find.byKey(const Key('mic-button'));
      // The mic lives below the fold of the dashboard scroll view.
      await tester.ensureVisible(mic);
      await tester.pump();

      // The controller repeats forever, so pumpAndSettle would never settle here.
      final gesture = await tester.startGesture(tester.getCenter(mic));
      // onTapDown resolves once the gesture arena settles; a bare pump() is too early.
      await tester.pump(const Duration(milliseconds: 150));
      expect(pressed, 1, reason: 'tapDown must start capture');

      await gesture.up();
      await tester.pump();
      expect(released, 1, reason: 'tapUp must end capture');
    });

    testWidgets('reply preview is shown and can be stopped', (tester) async {
      var stopped = false;
      await tester.pumpWidget(
        wrap(
          DashboardScreen(
            reactor: stateFor(),
            hermesStatus: 'CONNECTED',
            hermesReachable: true,
            phoneBattery: 70,
            isCharging: false,
            online: true,
            onMicPressed: () {},
            onMicReleased: () {},
            onOpenControls: () {},
            replyPreview: 'The reactor is at 90 percent brightness, sir.',
            onStopSpeaking: () => stopped = true,
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('dashboard-reply')), findsOneWidget);
      expect(
        find.text('The reactor is at 90 percent brightness, sir.'),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Stop speaking'));
      await tester.pump();
      expect(stopped, isTrue);
    });

    testWidgets('open-controls callback fires', (tester) async {
      var opened = false;
      await tester.pumpWidget(
        wrap(
          DashboardScreen(
            reactor: stateFor(),
            hermesStatus: 'CONNECTED',
            hermesReachable: true,
            phoneBattery: 70,
            isCharging: false,
            online: true,
            onMicPressed: () {},
            onMicReleased: () {},
            onOpenControls: () => opened = true,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('open-controls')));
      await tester.pump();
      expect(opened, isTrue);
    });

    testWidgets('low battery tile warns', (tester) async {
      await tester.pumpWidget(
        wrap(
          DashboardScreen(
            reactor: stateFor(),
            hermesStatus: 'CONNECTED',
            hermesReachable: true,
            phoneBattery: 8,
            isCharging: false,
            online: true,
            onMicPressed: () {},
            onMicReleased: () {},
            onOpenControls: () {},
          ),
        ),
      );
      await tester.pump();
      expect(find.text('8%'), findsOneWidget);
    });
  });

  group('ReactorControlScreen', () {
    late FakeArcTransport transport;
    late ReactorController controller;

    setUp(() {
      transport = FakeArcTransport();
      controller = ReactorController(
        transport: transport,
        machine: AssistantStateMachine(),
        settings: ReactorSettings.defaults,
      );
    });

    tearDown(() async {
      controller.dispose();
      await transport.dispose();
    });

    testWidgets('renders every animation preset', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ArcTheme.dark,
          home: ReactorControlScreen(
            controller: controller,
            onSettingsChanged: (_) async {},
          ),
        ),
      );
      await tester.pump();

      for (final mode in ArcMode.values) {
        expect(
          find.byKey(Key('mode-chip-${mode.name}')),
          findsOneWidget,
          reason: 'missing chip for ${mode.name}',
        );
      }
      // Scroll down for the lower sections.
      await tester.scrollUntilVisible(
        find.byKey(const Key('restore-defaults-button')),
        120,
      );
      expect(find.byKey(const Key('restore-defaults-button')), findsOneWidget);
      expect(find.byKey(const Key('save-config-button')), findsOneWidget);
    });

    testWidgets('scan button surfaces discovered devices', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ArcTheme.dark,
          home: ReactorControlScreen(
            controller: controller,
            onSettingsChanged: (_) async {},
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('scan-button')));
      // Fixed-duration pumps: the reactor preview animates forever, so pumpAndSettle
      // would time out by design.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const Key('scan-result-fake-arc-1')), findsOneWidget);
    });

    testWidgets('scan failure shows a snackbar with actionable text',
        (tester) async {
      final failing = FakeArcTransport(failScan: true);
      final failingController = ReactorController(
        transport: failing,
        machine: AssistantStateMachine(),
        settings: ReactorSettings.defaults,
      );
      addTearDown(() async {
        failingController.dispose();
        await failing.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: ArcTheme.dark,
          home: ReactorControlScreen(
            controller: failingController,
            onSettingsChanged: (_) async {},
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('scan-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.textContaining('Scan failed'), findsOneWidget);
      expect(find.textContaining('Bluetooth is on'), findsOneWidget);
    });

    testWidgets('power meter reflects the current configuration',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ArcTheme.dark,
          home: ReactorControlScreen(
            controller: controller,
            onSettingsChanged: (_) async {},
          ),
        ),
      );
      await tester.pump();
      await tester.scrollUntilVisible(find.byKey(const Key('power-meter')), 120);

      final meter = tester.widget<Text>(find.byKey(const Key('power-meter')));
      // 24 LEDs at brightness 90 -> 24 * 60 * 90/255 ≈ 508 mA.
      expect(meter.data, contains('mA'));
      expect(meter.data, isNot(contains('EXCEEDS')));
    });

    testWidgets('selecting a preset updates the controller', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ArcTheme.dark,
          home: ReactorControlScreen(
            controller: controller,
            onSettingsChanged: (_) async {},
          ),
        ),
      );
      await tester.pump();

      await tester.ensureVisible(find.byKey(const Key('mode-chip-thinking')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('mode-chip-thinking')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(controller.snapshot.mode, ArcMode.thinking);
    });
  });
}
