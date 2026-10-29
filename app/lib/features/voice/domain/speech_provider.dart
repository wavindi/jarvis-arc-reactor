/// Speech abstraction (spec §5 Module C).
///
/// Two hard rules encoded here:
///  1. Recognition and synthesis are **replaceable providers**, so an offline engine, an
///     on-device model or a cloud service can be swapped without touching the app.
///  2. The UI must be able to tell the user *before* they speak whether a provider needs
///     the network — we never silently upload audio.
library;

/// Where a provider runs. Drives the "requires internet" badges in the UI.
enum ProviderReach { onDevice, network }

/// Why a speech operation failed. Typed so the UI can offer the right recovery.
enum SpeechFailure {
  /// No engine installed / language pack missing.
  unavailable,

  /// Device has no internet but the provider is network-only.
  offline,

  /// User or OS denied microphone access.
  permissionDenied,

  /// Nothing was heard (silence / too short).
  noSpeech,

  /// Provider returned an error.
  providerError,

  /// Cancelled by the user.
  cancelled,
}

class SpeechException implements Exception {
  const SpeechException(this.failure, [this.detail = '']);

  final SpeechFailure failure;
  final String detail;

  @override
  String toString() => 'SpeechException(${failure.name}${detail.isEmpty ? '' : ': $detail'})';
}

class SpeechProviderInfo {
  const SpeechProviderInfo({
    required this.id,
    required this.label,
    required this.reach,
    required this.supportsOffline,
    this.locales = const [],
  });

  final String id;
  final String label;
  final ProviderReach reach;

  /// Whether this provider can run with no network at all.
  final bool supportsOffline;
  final List<String> locales;
}

class RecognitionResult {
  const RecognitionResult({
    required this.text,
    required this.confidence,
    required this.locale,
    required this.isFinal,
  });

  final String text;
  final double confidence;
  final String locale;
  final bool isFinal;
}

/// Push-to-talk recognition contract.
///
/// Implementations must:
///  * emit partial results while the user speaks, then one final result;
///  * throw [SpeechException] with a precise [SpeechFailure] instead of returning '';
///  * release the microphone on stop() and cancel().
abstract class SpeechRecognizer {
  /// Provider metadata for the settings UI.
  SpeechProviderInfo get info;

  /// Locales this device can actually recognise right now (language packs differ).
  Future<List<String>> availableLocales();

  /// Begins capture. Must be called from a user gesture (Android requirement).
  Future<void> start({required String locale, bool preferOffline = true});

  /// Partial and final results as they arrive.
  Stream<RecognitionResult> get results;

  /// Stops capture and lets the engine emit its final result.
  Future<void> stop();

  /// Aborts capture and discards any result.
  Future<void> cancel();

  Future<void> dispose();
}

/// Speech synthesis contract.
abstract class SpeechSynthesizer {
  SpeechProviderInfo get info;

  /// Locales with usable voice data installed.
  Future<List<String>> availableLocales();

  /// Speaks [text]. Completes when playback finishes or is stopped.
  Future<void> speak(
    String text, {
    required String locale,
    double rate = 1.0,
    double pitch = 1.0,
  });

  Future<void> stop();

  Stream<bool> get speakingChanges;

  Future<void> dispose();
}
