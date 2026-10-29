import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/protocol/arc_protocol.dart';
import 'power_model.dart';
import 'reactor_settings.dart';

/// Persistence for reactor settings. Abstracted so tests use an in-memory store and the app
/// uses SharedPreferences (non-sensitive, offline-first per spec §8).
abstract class SettingsStore {
  Future<Map<String, dynamic>?> read();
  Future<void> write(Map<String, dynamic> value);
  Future<void> clear();
}

class SharedPreferencesSettingsStore implements SettingsStore {
  static const _key = 'reactor_settings_v1';

  @override
  Future<Map<String, dynamic>?> read() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      // Corrupt payload: fall back to defaults rather than crashing at startup.
      return null;
    }
  }

  @override
  Future<void> write(Map<String, dynamic> value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(value));
  }

  @override
  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}

/// In-memory store for tests and the first launch before persistence is ready.
class MemorySettingsStore implements SettingsStore {
  MemorySettingsStore([this._value]);

  Map<String, dynamic>? _value;

  @override
  Future<Map<String, dynamic>?> read() async => _value;

  @override
  Future<void> write(Map<String, dynamic> value) async => _value = value;

  @override
  Future<void> clear() async => _value = null;
}

/// Controller owning [ReactorSettings].
///
/// Mutations validate and clamp before storing: the UI can pass raw slider values and the
/// persisted state stays hardware-safe (spec §3 "safe default brightness limit").
class ReactorSettingsController extends StateNotifier<ReactorSettings> {
  ReactorSettingsController(this._store) : super(ReactorSettings.defaults);

  final SettingsStore _store;

  Future<void> load() async {
    final raw = await _store.read();
    if (raw == null) return;
    var loaded = ReactorSettings.fromJson(raw);
    // Repair legacy/unsafe persisted values instead of pushing them to hardware.
    if (!loaded.isValid) {
      loaded = _repair(loaded);
    }
    state = loaded;
  }

  ReactorSettings _repair(ReactorSettings settings) {
    final brightness = settings.brightness
        .clamp(0, PowerModel.standard.maxBrightness)
        .toInt();
    final ledCount = settings.ledCount.clamp(1, kMaxLeds).toInt();
    var repaired = settings.copyWith(brightness: brightness, ledCount: ledCount);
    if (!repaired.powerEstimate.bySafeBudget) {
      // Reduce brightness until the install fits the current budget.
      final safe = PowerModel.standard.maxSafeBrightness(ledCount: repaired.ledCount);
      repaired = repaired.copyWith(brightness: safe);
    }
    return repaired;
  }

  Future<void> _commit(ReactorSettings next) async {
    state = next.copyWith(lastUpdated: DateTime.now());
    await _store.write(state.toJson());
  }

  Future<void> setLedCount(int count) async {
    final clamped = count.clamp(1, kMaxLeds).toInt();
    var next = state.copyWith(ledCount: clamped);
    if (!next.powerEstimate.bySafeBudget) {
      next = next.copyWith(
        brightness: PowerModel.standard.maxSafeBrightness(ledCount: clamped),
      );
    }
    await _commit(next);
  }

  Future<void> setBrightness(int brightness) async {
    final capped = brightness.clamp(0, PowerModel.standard.maxBrightness).toInt();
    final next = state.copyWith(brightness: capped);
    await _commit(next);
  }

  Future<void> setSpeed(int speed) async {
    await _commit(state.copyWith(speed: speed.clamp(0, 255).toInt()));
  }

  Future<void> setMode(ArcMode mode) async => _commit(state.copyWith(mode: mode));

  Future<void> setCustomColor(int rgb) async =>
      _commit(state.copyWith(customColor: rgb & 0xFFFFFF, mode: ArcMode.custom));

  Future<void> setDevice({required String id, required String name}) async =>
      _commit(state.copyWith(deviceId: id, deviceName: name));

  Future<void> setAutoReconnect(bool enabled) async =>
      _commit(state.copyWith(autoReconnect: enabled));

  Future<void> restoreDefaults() async {
    state = ReactorSettings.defaults;
    await _store.clear();
  }
}

/// Overridden in main() with the real store; tests override with [MemorySettingsStore].
final settingsStoreProvider = Provider<SettingsStore>((ref) {
  return SharedPreferencesSettingsStore();
});

final reactorSettingsProvider =
    StateNotifierProvider<ReactorSettingsController, ReactorSettings>((ref) {
  final controller = ReactorSettingsController(ref.watch(settingsStoreProvider));
  // Load asynchronously; the UI starts from safe defaults in the meantime.
  unawaited(controller.load());
  return controller;
});
