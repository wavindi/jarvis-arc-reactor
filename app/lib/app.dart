import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/protocol/arc_protocol.dart';
import 'features/assistant/assistant_state_machine.dart';
import 'features/hermes/data/hermes_client.dart';
import 'features/phone/phone_events.dart';
import 'features/reactor/application/reactor_controller.dart';
import 'features/reactor/data/arc_ble_transport.dart';
import 'features/reactor/data/reactive_arc_transport.dart';
import 'features/reactor/domain/settings_controller.dart';
import 'features/settings/gateway_config.dart';
import 'features/ui/arc_theme.dart';
import 'features/ui/dashboard_screen.dart';
import 'features/ui/reactor_control_screen.dart';
import 'features/ui/settings_screen.dart';
import 'features/voice/application/voice_controller.dart';
import 'features/voice/data/android_speech.dart';
import 'features/voice/domain/speech_provider.dart';

/// Composition root.
///
/// Everything is injected here so the whole app is drivable in tests with fakes, and so no
/// subsystem reaches across into another (spec §2). This is the only file that knows the
/// concrete implementations exist.
class JarvisApp extends ConsumerStatefulWidget {
  const JarvisApp({
    super.key,
    this.transportOverride,
    this.recognizerOverride,
    this.synthesizerOverride,
    this.hermesOverride,
    this.phoneEventsOverride,
  });

  /// Test seams. Null in production, where the real adapters are constructed.
  final ArcBleTransport? transportOverride;
  final SpeechRecognizer? recognizerOverride;
  final SpeechSynthesizer? synthesizerOverride;
  final HermesClient? hermesOverride;
  final PhoneEvents? phoneEventsOverride;

  @override
  ConsumerState<JarvisApp> createState() => _JarvisAppState();
}

class _JarvisAppState extends ConsumerState<JarvisApp> {
  late final ArcBleTransport _transport;
  late final SpeechRecognizer _recognizer;
  late final SpeechSynthesizer _synthesizer;
  late final PhoneEvents _phoneEvents;

  final _machine = AssistantStateMachine();
  ReactorController? _reactor;
  VoiceController? _voice;

  bool _online = false;
  int _batteryLevel = 0;
  bool _isCharging = false;
  String _hermesStatus = 'UNKNOWN';
  bool _hermesReachable = false;

  StreamSubscription<ReactorState>? _reactorSub;
  StreamSubscription<VoiceTurnState>? _voiceSub;
  StreamSubscription<bool>? _onlineSub;
  StreamSubscription<PhoneBatteryState>? _batterySub;

  @override
  void initState() {
    super.initState();
    _transport = widget.transportOverride ?? ReactiveArcTransport();
    _recognizer = widget.recognizerOverride ?? AndroidSpeechRecognizer();
    _synthesizer = widget.synthesizerOverride ?? AndroidSpeechSynthesizer();
    _phoneEvents = widget.phoneEventsOverride ?? PhoneEvents();

    _bootstrap();
  }

  Future<void> _bootstrap() async {
    // Settings load first: the controller needs a valid configuration before it connects.
    final settingsController = ref.read(reactorSettingsProvider.notifier);
    await settingsController.load();
    final settings = ref.read(reactorSettingsProvider);

    _reactor = ReactorController(
      transport: _transport,
      machine: _machine,
      settings: settings,
    );
    _reactorSub = _reactor!.stream.listen((_) => _onReactorChanged());

    _voice = VoiceController(
      recognizer: _recognizer,
      synthesizer: _synthesizer,
      hermes: _hermesClient(),
      machine: _machine,
      chatSessionId: 'jarvis-mobile',
      onModeChanged: (mode) async {
        // Voice decisions always flow through the reactor controller so the preview and
        // the hardware cannot disagree.
        await _reactor?.setMode(mode);
      },
    );
    _voiceSub = _voice!.stream.listen((next) => _onVoiceChanged(next));

    _onlineSub = _phoneEvents.online.listen((online) {
      if (!mounted) return;
      setState(() => _online = online);
    });
    _batterySub = _phoneEvents.battery.listen((battery) {
      if (!mounted) return;
      setState(() {
        _batteryLevel = battery.level;
        _isCharging = battery.isCharging;
      });
      // Module F: low battery and charging drive the reactor's own animations.
      if (battery.isLow) {
        _reactor?.setMode(ArcMode.lowBattery);
      } else if (battery.isCharging) {
        _reactor?.setMode(ArcMode.charging);
      }
    });
    await _phoneEvents.start();

    await _refreshHermesHealth();

    if (mounted) setState(() {});
  }

  HermesClient _hermesClient() {
    if (widget.hermesOverride != null) return widget.hermesOverride!;
    final config = ref.read(gatewayConfigProvider);
    return HermesClient(baseUrl: config.baseUrl, token: config.token);
  }

  /// Health is a public endpoint, so "is Hermes reachable" never needs a valid token —
  /// that lets the UI distinguish a network problem from a bad token.
  Future<void> _refreshHermesHealth() async {
    final config = ref.read(gatewayConfigProvider);
    if (config.baseUrl.isEmpty) {
      if (mounted) {
        setState(() {
          _hermesStatus = 'NOT CONFIGURED';
          _hermesReachable = false;
        });
      }
      return;
    }
    final health = await _hermesClient().health();
    if (!mounted) return;
    setState(() {
      _hermesReachable = health.reachable && health.hermesAvailable;
      _hermesStatus = health.reachable
          ? (health.hermesAvailable ? 'CONNECTED' : 'AGENT DOWN')
          : 'OFFLINE';
    });
  }

  void _onReactorChanged() {
    if (mounted) setState(() {});
  }

  void _onVoiceChanged(VoiceTurnState state) {
    if (!mounted) return;
    setState(() {});
    // Mirror voice stages onto the reactor (steps 2, 7, 9, 11).
    if (state.stage == TurnStage.failed) {
      _reactor?.setMode(ArcMode.error);
    }
  }

  @override
  void dispose() {
    _onlineSub?.cancel();
    _batterySub?.cancel();
    _reactorSub?.cancel();
    _voiceSub?.cancel();
    _reactor?.dispose();
    _voice?.dispose();
    _transport.dispose();
    _recognizer.dispose();
    _synthesizer.dispose();
    _phoneEvents.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reactor = _reactor;
    final voice = _voice;
    if (reactor == null || voice == null) {
      return MaterialApp(
        theme: ArcTheme.dark,
        home: const Scaffold(
          backgroundColor: ArcTheme.background,
          body: Center(
            child: CircularProgressIndicator(color: ArcTheme.cyan),
          ),
        ),
      );
    }

    return MaterialApp(
      title: 'JARVIS × HERMES',
      debugShowCheckedModeBanner: false,
      theme: ArcTheme.dark,
      home: Navigator(
        onGenerateRoute: (settings) => MaterialPageRoute(
          builder: (_) => DashboardScreen(
            reactor: reactor.snapshot,
            hermesStatus: _hermesStatus,
            hermesReachable: _hermesReachable,
            phoneBattery: _batteryLevel,
            isCharging: _isCharging,
            online: _online,
            voiceStageLabel: _voiceStageLabel(voice.snapshot),
            replyPreview:
                voice.snapshot.reply.isEmpty ? null : voice.snapshot.reply,
            onStopSpeaking: voice.stopSpeaking,
            onMicPressed: () => voice.startListening(),
            onMicReleased: () => voice.stopAndSend(),
            onOpenControls: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => ReactorControlScreen(
                    controller: reactor,
                    onSettingsChanged: (settings) async {
                      await ref
                          .read(reactorSettingsProvider.notifier)
                          .setBrightness(settings.brightness);
                      await ref
                          .read(reactorSettingsProvider.notifier)
                          .setLedCount(settings.ledCount);
                      await ref
                          .read(reactorSettingsProvider.notifier)
                          .setSpeed(settings.speed);
                      await reactor.applySettings(settings);
                    },
                  ),
                ),
              );
            },
          ),
        ),
      ),
      routes: {
        '/settings': (_) => const SettingsScreen(),
      },
    );
  }

  String? _voiceStageLabel(VoiceTurnState state) {
    switch (state.stage) {
      case TurnStage.listening:
        return 'LISTENING…';
      case TurnStage.transcribing:
        return 'PROCESSING…';
      case TurnStage.thinking:
        return 'THINKING…';
      case TurnStage.speaking:
        return 'SPEAKING…';
      case TurnStage.failed:
        final failure = state.failure;
        return failure == null
            ? 'FAILED'
            : VoiceController.describeFailure(failure).toUpperCase();
      case TurnStage.cancelled:
        return 'CANCELLED';
      case TurnStage.idle:
      case TurnStage.done:
        return null;
    }
  }
}
