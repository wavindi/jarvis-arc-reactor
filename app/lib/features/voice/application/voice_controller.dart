import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/protocol/arc_protocol.dart';
import '../../assistant/assistant_state_machine.dart';
import '../../hermes/data/hermes_client.dart';
import '../domain/speech_provider.dart';

/// Where the turn currently is. Mirrors the machine's modes but stays explicit about the
/// failure paths, which the UI must show rather than hide.
enum TurnStage {
  idle,
  listening,
  transcribing,
  thinking,
  speaking,
  done,
  failed,
  cancelled,
}

class VoiceTurnState {
  const VoiceTurnState({
    required this.stage,
    this.transcript = '',
    this.partialTranscript = '',
    this.reply = '',
    this.failure,
    this.failureDetail = '',
  });

  final TurnStage stage;
  final String transcript;
  final String partialTranscript;
  final String reply;
  final SpeechFailure? failure;
  final String failureDetail;

  bool get isBusy =>
      stage == TurnStage.listening ||
      stage == TurnStage.transcribing ||
      stage == TurnStage.thinking ||
      stage == TurnStage.speaking;

  VoiceTurnState copyWith({
    TurnStage? stage,
    String? transcript,
    String? partialTranscript,
    String? reply,
    SpeechFailure? failure,
    String? failureDetail,
  }) {
    return VoiceTurnState(
      stage: stage ?? this.stage,
      transcript: transcript ?? this.transcript,
      partialTranscript: partialTranscript ?? this.partialTranscript,
      reply: reply ?? this.reply,
      failure: failure ?? this.failure,
      failureDetail: failureDetail ?? this.failureDetail,
    );
  }
}

/// Orchestrates one push-to-talk turn (spec §5 Module C, steps 1–11).
///
/// The ordering is the contract:
///   mic → LISTENING on the reactor → recognise → THINKING → Hermes → SPEAKING → TTS →
///   STANDBY.
/// Every step is cancellable, and every failure ends in a definite state with a reason —
/// nothing is left silently pending.
class VoiceController extends StateNotifier<VoiceTurnState> {
  VoiceController({
    required SpeechRecognizer recognizer,
    required SpeechSynthesizer synthesizer,
    required HermesClient hermes,
    required this.machine,
    required this.onModeChanged,
    required this.chatSessionId,
    this.locale = 'ar-TN',
    this.maxTurnDuration = const Duration(seconds: 60),
  })  : _recognizer = recognizer,
        _synthesizer = synthesizer,
        _hermes = hermes,
        super(const VoiceTurnState(stage: TurnStage.idle));

  /// Public read-only snapshot (`StateNotifier.state` is protected).
  VoiceTurnState get snapshot => state;

  final SpeechRecognizer _recognizer;
  final SpeechSynthesizer _synthesizer;
  final HermesClient _hermes;
  final AssistantStateMachine machine;

  /// Push a mode change to the reactor without the voice layer knowing about BLE.
  final Future<void> Function(ArcMode mode) onModeChanged;

  /// Conversation id sent to the gateway so Hermes keeps one thread per user.
  final String chatSessionId;

  /// Priority locale: Tunisian Derja. Engines usually fall back to MSA (`ar-SA`).
  final String locale;

  /// Hard ceiling for a single spoken turn, so a stuck engine cannot hold the mic.
  final Duration maxTurnDuration;

  StreamSubscription<RecognitionResult>? _resultSub;
  Timer? _turnTimer;
  String _bestTranscript = '';
  bool _cancelRequested = false;

  /// Step 1–4: user pressed the mic. Starts capture and lights LISTENING.
  Future<void> startListening() async {
    if (state.isBusy) return;
    _cancelRequested = false;
    _bestTranscript = '';
    state = const VoiceTurnState(stage: TurnStage.listening, partialTranscript: '');

    await _setMode(StateTrigger.voiceStart);

    _resultSub?.cancel();
    _resultSub = _recognizer.results.listen(
      (result) {
        if (result.text.isEmpty) return;
        // Keep the longest hypothesis: partials often arrive truncated or out of order.
        if (result.text.length >= _bestTranscript.length) {
          _bestTranscript = result.text;
          state = state.copyWith(partialTranscript: result.text);
        }
      },
      onError: (Object error) {
        final failure = error is SpeechException ? error.failure : SpeechFailure.providerError;
        _fail(failure, error.toString());
      },
    );

    _turnTimer?.cancel();
    _turnTimer = Timer(maxTurnDuration, () {
      if (state.stage == TurnStage.listening) {
        unawaited(stopAndSend());
      }
    });

    try {
      await _recognizer.start(locale: locale);
    } on SpeechException catch (error) {
      _fail(error.failure, error.detail);
    }
  }

  /// Step 5–11: stop capture, send to Hermes, speak the reply, return to standby.
  Future<void> stopAndSend({bool speak = true}) async {
    if (state.stage != TurnStage.listening) return;
    _turnTimer?.cancel();
    state = state.copyWith(stage: TurnStage.transcribing);

    try {
      await _recognizer.stop();
    } on SpeechException catch (error) {
      _fail(error.failure, error.detail);
      return;
    }

    // Give the engine a moment to deliver its final hypothesis.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    final prompt = _bestTranscript.trim();
    if (_cancelRequested) {
      await _cancel();
      return;
    }
    if (prompt.isEmpty) {
      _fail(SpeechFailure.noSpeech, 'Nothing was recognised.');
      return;
    }

    state = state.copyWith(transcript: prompt, stage: TurnStage.thinking);
    await _setMode(StateTrigger.voiceCaptured);

    HermesReply reply;
    try {
      reply = await _hermes.chat(message: prompt, sessionId: chatSessionId);
    } on HermesFailure catch (error) {
      // Distinguish "no network" from "agent failed": the first is expected offline.
      final failure = error.code == 'offline' || error.code == 'timeout'
          ? SpeechFailure.offline
          : SpeechFailure.providerError;
      await _setMode(StateTrigger.error);
      _fail(failure, '${error.code}: ${error.message}');
      return;
    }

    state = state.copyWith(reply: reply.content, stage: TurnStage.speaking);
    await _setMode(StateTrigger.voiceSpeaking);

    if (speak) {
      try {
        await _synthesizer.speak(reply.content, locale: locale);
      } on SpeechException catch (error) {
        // A TTS failure must not lose the reply: show it and stop cleanly.
        state = state.copyWith(
          stage: TurnStage.done,
          failure: error.failure,
          failureDetail: 'Text-to-speech unavailable: ${error.detail}',
        );
        await _setMode(StateTrigger.voiceStop);
        return;
      }
    }

    state = state.copyWith(stage: TurnStage.done);
    await _setMode(StateTrigger.voiceStop);
  }

  /// User aborted the turn (cancellation must be immediate and silent).
  Future<void> cancel() async {
    _cancelRequested = true;
    _turnTimer?.cancel();
    await _cancel();
  }

  Future<void> _cancel() async {
    await _resultSub?.cancel();
    _resultSub = null;
    try {
      await _recognizer.cancel();
    } catch (_) {
      // Cancelling an already-stopped engine is not an error worth surfacing.
    }
    await _synthesizer.stop();
    state = const VoiceTurnState(stage: TurnStage.cancelled);
    await _setMode(StateTrigger.voiceStop);
  }

  /// Stops playback mid-sentence.
  Future<void> stopSpeaking() async {
    await _synthesizer.stop();
    state = state.copyWith(stage: TurnStage.done);
    await _setMode(StateTrigger.voiceStop);
  }

  Future<void> _setMode(StateTrigger trigger) async {
    final decision = machine.trigger(trigger);
    await onModeChanged(decision.mode);
  }

  void _fail(SpeechFailure failure, String detail) {
    _turnTimer?.cancel();
    state = VoiceTurnState(
      stage: TurnStage.failed,
      transcript: state.transcript,
      reply: state.reply,
      failure: failure,
      failureDetail: detail,
    );
    unawaited(_setMode(StateTrigger.voiceStop));
  }

  /// Human-readable hint for the UI, including whether a retry needs the network.
  static String describeFailure(SpeechFailure failure) => switch (failure) {
        SpeechFailure.unavailable =>
          'No speech engine available for this language. Install a language pack '
              'or choose another provider in Settings.',
        SpeechFailure.offline =>
          'Hermes needs a network connection. Local reactor control still works.',
        SpeechFailure.permissionDenied =>
          'Microphone permission denied. Grant it in Android settings.',
        SpeechFailure.noSpeech => 'Nothing was heard. Hold the mic and speak again.',
        SpeechFailure.providerError => 'The speech or AI provider returned an error.',
        SpeechFailure.cancelled => 'Cancelled.',
      };

  @override
  void dispose() {
    _turnTimer?.cancel();
    _resultSub?.cancel();
    super.dispose();
  }
}
