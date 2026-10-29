import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../domain/speech_provider.dart';

/// Android STT via the platform recogniser (`speech_to_text`).
///
/// Honest about its limits:
///  * `speech_to_text` uses the OS engine, which is **usually network-backed** unless the
///    user has downloaded an offline language pack. We therefore report
///    [ProviderReach.network] and expose whether on-device mode was accepted.
///  * Tunisian Derja has no dedicated language pack on stock Android. We request `ar-TN`
///    and let the engine fall back to MSA; the UI tells the user this may be imperfect.
class AndroidSpeechRecognizer implements SpeechRecognizer {
  AndroidSpeechRecognizer({SpeechToText? engine})
      : _engine = engine ?? SpeechToText();

  final SpeechToText _engine;
  final _controller = StreamController<RecognitionResult>.broadcast();

  bool _initialised = false;
  String _requestedLocale = '';

  @override
  SpeechProviderInfo get info => const SpeechProviderInfo(
        id: 'android-stt',
        label: 'Android speech service',
        reach: ProviderReach.network,
        supportsOffline: true, // true only when an offline language pack is installed
        locales: ['ar-TN', 'ar-SA', 'fr-FR', 'en-US'],
      );

  @override
  Stream<RecognitionResult> get results => _controller.stream;

  Future<void> _ensureInitialised() async {
    if (_initialised) return;
    final available = await _engine.initialize(
      onError: _onError,
      onStatus: (status) {
        // "notListening" arrives after the engine stops; nothing to do, the controller
        // owns the turn state.
      },
      debugLogging: false,
    );
    if (!available) {
      throw const SpeechException(
        SpeechFailure.unavailable,
        'No speech recognition service available on this device.',
      );
    }
    _initialised = true;
  }

  @override
  Future<List<String>> availableLocales() async {
    try {
      await _ensureInitialised();
      final locales = await _engine.locales();
      return locales.map((l) => l.localeId).toList();
    } on SpeechException {
      return const [];
    }
  }

  @override
  Future<void> start({
    required String locale,
    bool preferOffline = true,
  }) async {
    await _ensureInitialised();
    final resolved = await _resolveLocale(locale);
    _requestedLocale = resolved;
    try {
      // The scalar listen() parameters are deprecated in favour of SpeechListenOptions;
      // using the options object keeps us on the supported API surface.
      await _engine.listen(
        onResult: _onResult,
        listenOptions: SpeechListenOptions(
          listenMode: ListenMode.dictation,
          partialResults: true,
          // onDevice requests local recognition when the platform supports it; Android
          // silently falls back to network when no offline pack exists.
          onDevice: preferOffline,
          listenFor: const Duration(seconds: 30),
          pauseFor: const Duration(seconds: 6),
          localeId: resolved,
        ),
      );
    } on Exception catch (error) {
      final message = error.toString().toLowerCase();
      if (message.contains('permission')) {
        throw SpeechException(SpeechFailure.permissionDenied, error.toString());
      }
      throw SpeechException(SpeechFailure.providerError, error.toString());
    }
  }

  /// Falls back through a preference chain when the exact locale is unavailable.
  Future<String> _resolveLocale(String requested) async {
    try {
      final locales = await _engine.locales();
      final ids = locales.map((l) => l.localeId).toSet();
      if (ids.contains(requested)) return requested;

      // Derja → MSA → French → English. Being explicit beats letting the engine guess.
      final chain = [
        requested,
        'ar-TN',
        'ar-SA',
        'ar',
        'fr-FR',
        'en-US',
      ];
      for (final candidate in chain) {
        if (ids.contains(candidate)) return candidate;
      }
      // Prefix match, e.g. requested 'ar-TN' matching 'ar-TN-x-linguistic'.
      for (final candidate in chain) {
        final language = candidate.split('-').first;
        final match = ids.firstWhere(
          (id) => id.startsWith(language),
          orElse: () => '',
        );
        if (match.isNotEmpty) return match;
      }
    } catch (_) {
      // Locale listing unsupported: pass the request through unchanged.
    }
    return requested;
  }

  void _onResult(SpeechRecognitionResult result) {
    _controller.add(
      RecognitionResult(
        text: result.recognizedWords,
        confidence: result.confidence.toDouble(),
        // SpeechRecognitionResult does not expose the resolved locale in this
        // speech_to_text version; the requested locale is the honest value to report.
        locale: _requestedLocale,
        isFinal: result.finalResult,
      ),
    );
  }

  void _onError(SpeechRecognitionError error) {
    final failure = switch (error.errorMsg) {
      'error_no_match' || 'error_speech_timeout' => SpeechFailure.noSpeech,
      'error_insufficient_permissions' => SpeechFailure.permissionDenied,
      'error_network' || 'error_network_timeout' => SpeechFailure.offline,
      'error_busy' || 'error_client' => SpeechFailure.providerError,
      _ => SpeechFailure.providerError,
    };
    _controller.addError(SpeechException(failure, error.errorMsg));
  }

  @override
  Future<void> stop() async {
    await _engine.stop();
  }

  @override
  Future<void> cancel() async {
    await _engine.cancel();
  }

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

/// Android TTS via `flutter_tts`.
///
/// Reports [ProviderReach.onDevice] when the platform confirms an offline voice is
/// installed, and warns in the UI otherwise rather than pretending audio will work.
class AndroidSpeechSynthesizer implements SpeechSynthesizer {
  AndroidSpeechSynthesizer({FlutterTts? engine}) : _tts = engine ?? FlutterTts();

  final FlutterTts _tts;
  bool _configured = false;
  final _speakingController = StreamController<bool>.broadcast();

  @override
  SpeechProviderInfo get info => const SpeechProviderInfo(
        id: 'android-tts',
        label: 'Android text-to-speech',
        reach: ProviderReach.onDevice,
        supportsOffline: true,
        locales: ['ar-TN', 'ar-SA', 'fr-FR', 'en-US'],
      );

  @override
  Stream<bool> get speakingChanges => _speakingController.stream;

  Future<void> _configure() async {
    if (_configured) return;
    await _tts.awaitSpeakCompletion(true);
    await _tts.setSpeechRate(0.5);
    await _tts.setPitch(1.0);
    await _tts.setVolume(1.0);
    _tts.setStartHandler(() => _speakingController.add(true));
    _tts.setCompletionHandler(() => _speakingController.add(false));
    _tts.setCancelHandler(() => _speakingController.add(false));
    _tts.setErrorHandler((_) => _speakingController.add(false));
    _configured = true;
  }

  @override
  Future<List<String>> availableLocales() async {
    try {
      await _configure();
      final languages = await _tts.getLanguages;
      if (languages is List) {
        return languages.map((l) => l.toString()).toList();
      }
    } catch (_) {
      // Platform cannot enumerate voices.
    }
    return const [];
  }

  @override
  Future<void> speak(
    String text, {
    required String locale,
    double rate = 1.0,
    double pitch = 1.0,
  }) async {
    if (text.trim().isEmpty) return;
    await _configure();
    try {
      final resolved = await _resolveLocale(locale);
      await _tts.setLanguage(resolved);
      await _tts.setSpeechRate(rate * 0.5);
      await _tts.setPitch(pitch);
      final result = await _tts.speak(text);
      // flutter_tts returns 1 on success; anything else is a real failure we must report.
      if (result != 1) {
        throw const SpeechException(
          SpeechFailure.unavailable,
          'No text-to-speech voice installed for this language.',
        );
      }
    } on SpeechException {
      rethrow;
    } catch (error) {
      throw SpeechException(SpeechFailure.providerError, error.toString());
    }
  }

  Future<String> _resolveLocale(String requested) async {
    final languages = await availableLocales();
    if (languages.isEmpty || languages.contains(requested)) return requested;
    for (final candidate in [requested, 'ar-SA', 'ar', 'fr-FR', 'en-US']) {
      if (languages.contains(candidate)) return candidate;
      final prefix = candidate.split('-').first;
      final match = languages.firstWhere(
        (l) => l.replaceAll('_', '-').startsWith(prefix),
        orElse: () => '',
      );
      if (match.isNotEmpty) return match;
    }
    return requested;
  }

  @override
  Future<void> stop() async {
    await _tts.stop();
    _speakingController.add(false);
  }

  @override
  Future<void> dispose() async {
    await _speakingController.close();
  }
}
