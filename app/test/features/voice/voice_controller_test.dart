import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jarvis_arc/core/protocol/arc_protocol.dart';
import 'package:jarvis_arc/features/assistant/assistant_state_machine.dart';
import 'package:jarvis_arc/features/hermes/data/hermes_client.dart';
import 'package:jarvis_arc/features/voice/application/voice_controller.dart';
import 'package:jarvis_arc/features/voice/domain/speech_provider.dart';

/// Scriptable recogniser: tests drive precisely which results arrive and when.
class FakeRecognizer implements SpeechRecognizer {
  FakeRecognizer({this.failOnStart, this.locales = const ['ar-TN', 'en-US']});

  final SpeechFailure? failOnStart;
  final List<String> locales;

  final _controller = StreamController<RecognitionResult>.broadcast();
  bool started = false;
  bool stopped = false;
  bool cancelled = false;
  String? startedLocale;
  bool? startedPreferOffline;

  @override
  SpeechProviderInfo get info => const SpeechProviderInfo(
        id: 'fake',
        label: 'Fake recogniser',
        reach: ProviderReach.onDevice,
        supportsOffline: true,
      );

  @override
  Future<List<String>> availableLocales() async => locales;

  @override
  Future<void> start({required String locale, bool preferOffline = true}) async {
    if (failOnStart != null) {
      throw SpeechException(failOnStart!, 'fake start failure');
    }
    started = true;
    startedLocale = locale;
    startedPreferOffline = preferOffline;
  }

  @override
  Stream<RecognitionResult> get results => _controller.stream;

  @override
  Future<void> stop() async => stopped = true;

  @override
  Future<void> cancel() async => cancelled = true;

  /// Pushes a hypothesis, mimicking a real engine's partial/final stream.
  void emit(String text, {bool isFinal = false}) {
    _controller.add(
      RecognitionResult(
        text: text,
        confidence: 0.9,
        locale: 'ar-TN',
        isFinal: isFinal,
      ),
    );
  }

  @override
  Future<void> dispose() async => _controller.close();
}

class FakeSynthesizer implements SpeechSynthesizer {
  FakeSynthesizer({this.failOnSpeak});

  final SpeechFailure? failOnSpeak;
  final List<String> spoken = [];
  bool stopped = false;

  @override
  SpeechProviderInfo get info => const SpeechProviderInfo(
        id: 'fake-tts',
        label: 'Fake TTS',
        reach: ProviderReach.onDevice,
        supportsOffline: true,
      );

  @override
  Future<List<String>> availableLocales() async => ['ar-TN'];

  @override
  Future<void> speak(
    String text, {
    required String locale,
    double rate = 1.0,
    double pitch = 1.0,
  }) async {
    if (failOnSpeak != null) throw SpeechException(failOnSpeak!, 'fake tts failure');
    spoken.add(text);
  }

  @override
  Future<void> stop() async => stopped = true;

  @override
  Stream<bool> get speakingChanges => const Stream.empty();

  @override
  Future<void> dispose() async {}
}

/// Records every mode the voice layer pushes toward the reactor.
class ModeRecorder {
  final List<ArcMode> modes = [];
  Future<void> call(ArcMode mode) async => modes.add(mode);
}

/// Hermes client double. We only override `chat`, which is what the controller uses.
class FakeHermesClient implements HermesClient {
  FakeHermesClient({this.reply = 'Done, sir.', this.failure});

  final String reply;
  final HermesFailure? failure;
  final List<String> prompts = [];

  @override
  String get baseUrl => 'https://fake.invalid';

  @override
  String? get token => 'fake';

  @override
  Duration get timeout => const Duration(seconds: 1);

  @override
  Future<HermesReply> chat({
    required String message,
    required String sessionId,
    bool confirmed = false,
  }) async {
    prompts.add(message);
    final fail = failure;
    if (fail != null) throw fail;
    return HermesReply(
      content: reply,
      messageId: 'm1',
      requestId: 'r1',
      durationMs: 5,
      toolEvents: const [],
    );
  }

  @override
  Future<HermesHealth> health() async => const HermesHealth(
        reachable: true,
        status: 'ok',
        hermesAvailable: true,
        apiVersion: '1',
      );

  @override
  Stream<HermesStreamEvent> stream({
    required String message,
    required String sessionId,
  }) =>
      const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late FakeRecognizer recognizer;
  late FakeSynthesizer synthesizer;
  late ModeRecorder modes;
  late AssistantStateMachine machine;
  late VoiceController controller;
  VoiceController? _built;

  VoiceController build({
    FakeRecognizer? withRecognizer,
    FakeSynthesizer? withSynthesizer,
    FakeHermesClient? hermes,
  }) {
    recognizer = withRecognizer ?? FakeRecognizer();
    synthesizer = withSynthesizer ?? FakeSynthesizer();
    modes = ModeRecorder();
    machine = AssistantStateMachine();
    controller = VoiceController(
      recognizer: recognizer,
      synthesizer: synthesizer,
      hermes: hermes ?? FakeHermesClient(),
      machine: machine,
      onModeChanged: modes.call,
      chatSessionId: 'session-1',
      maxTurnDuration: const Duration(seconds: 5),
    );
    _built = controller;
    return controller;
  }

  tearDown(() async {
    // Only dispose what a test actually built: the messaging group never builds one.
    _built?.dispose();
    _built = null;
    if (_built == null) {
      await recognizer.dispose();
      await synthesizer.dispose();
    }
  });

  group('happy path', () {
    test('runs the full 11-step sequence', () async {
      build();
      expect(controller.state.stage, TurnStage.idle);

      await controller.startListening();
      expect(recognizer.started, isTrue);
      expect(controller.state.stage, TurnStage.listening);
      // Step 2–3: LISTENING is pushed to the reactor first.
      expect(modes.modes.first, ArcMode.listening);

      recognizer.emit('chhal el wa9t');
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.partialTranscript, 'chhal el wa9t');

      await controller.stopAndSend();

      // Step 5–6: transcript went to Hermes.
      expect(recognizer.stopped, isTrue);
      expect(controller.state.transcript, 'chhal el wa9t');
      // Step 7–9: THINKING → reply → SPEAKING.
      expect(modes.modes, contains(ArcMode.thinking));
      expect(modes.modes, contains(ArcMode.speaking));
      expect(controller.state.reply, 'Done, sir.');
      // Step 10: TTS spoke the reply.
      expect(synthesizer.spoken, ['Done, sir.']);
      // Step 11: back to standby.
      expect(controller.state.stage, TurnStage.done);
      expect(modes.modes.last, ArcMode.standby);
    });

    test('requests Tunisian Arabic by default', () async {
      build();
      await controller.startListening();
      expect(recognizer.startedLocale, 'ar-TN');
      expect(recognizer.startedPreferOffline, isTrue);
    });

    test('keeps the longest hypothesis across partials', () async {
      build();
      await controller.startListening();
      recognizer.emit('chhal');
      await Future<void>.delayed(Duration.zero);
      recognizer.emit('chhal el wa9t');
      await Future<void>.delayed(Duration.zero);
      // A shorter trailing partial must not overwrite the better one.
      recognizer.emit('chhal');
      await Future<void>.delayed(Duration.zero);

      await controller.stopAndSend();
      expect(controller.state.transcript, 'chhal el wa9t');
    });
  });

  group('failure paths', () {
    test('empty transcript fails with noSpeech instead of calling Hermes', () async {
      final hermes = FakeHermesClient();
      build(hermes: hermes);
      await controller.startListening();
      await controller.stopAndSend();

      expect(controller.state.stage, TurnStage.failed);
      expect(controller.state.failure, SpeechFailure.noSpeech);
      expect(hermes.prompts, isEmpty, reason: 'must not send an empty prompt');
    });

    test('offline Hermes failure is reported as offline, not success', () async {
      build(
        hermes: FakeHermesClient(
          failure: const HermesFailure('offline', 'no network'),
        ),
      );
      await controller.startListening();
      recognizer.emit('test');
      await Future<void>.delayed(Duration.zero);
      await controller.stopAndSend();

      expect(controller.state.stage, TurnStage.failed);
      expect(controller.state.failure, SpeechFailure.offline);
      // The reactor shows a definite state, never a stuck THINKING.
      expect(modes.modes, contains(ArcMode.error));
      expect(controller.state.reply, isEmpty);
    });

    test('recogniser start failure is surfaced', () async {
      build(withRecognizer: FakeRecognizer(failOnStart: SpeechFailure.permissionDenied));
      await controller.startListening();
      expect(controller.state.stage, TurnStage.failed);
      expect(controller.state.failure, SpeechFailure.permissionDenied);
    });

    test('TTS failure keeps the reply visible', () async {
      build(
        withSynthesizer: FakeSynthesizer(failOnSpeak: SpeechFailure.unavailable),
      );
      await controller.startListening();
      recognizer.emit('hello');
      await Future<void>.delayed(Duration.zero);
      await controller.stopAndSend();

      // The reply still reached the user as text; only audio failed.
      expect(controller.state.reply, 'Done, sir.');
      expect(controller.state.failure, SpeechFailure.unavailable);
      expect(controller.state.stage, TurnStage.done);
    });
  });

  group('cancellation', () {
    test('cancel stops capture and does not call Hermes', () async {
      final hermes = FakeHermesClient();
      build(hermes: hermes);
      await controller.startListening();
      recognizer.emit('half a sentence');
      await Future<void>.delayed(Duration.zero);

      await controller.cancel();

      expect(recognizer.cancelled, isTrue);
      expect(controller.state.stage, TurnStage.cancelled);
      expect(hermes.prompts, isEmpty);
      expect(modes.modes.last, ArcMode.standby);
    });

    test('cancel while speaking stops playback', () async {
      build();
      await controller.startListening();
      recognizer.emit('hi');
      await Future<void>.delayed(Duration.zero);
      await controller.stopAndSend();

      await controller.stopSpeaking();
      expect(synthesizer.stopped, isTrue);
    });
  });

  group('failure messaging', () {
    test('every failure has a non-empty user-facing message', () {
      for (final failure in SpeechFailure.values) {
        expect(VoiceController.describeFailure(failure), isNotEmpty);
      }
    });

    test('offline message mentions that local control still works', () {
      expect(
        VoiceController.describeFailure(SpeechFailure.offline),
        contains('reactor control still works'),
      );
    });
  });
}
