import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Gateway connection settings the user enters once.
class GatewayConfig {
  const GatewayConfig({required this.baseUrl, this.token});

  final String baseUrl;
  final String? token;

  bool get isConfigured => baseUrl.isNotEmpty && (token?.isNotEmpty ?? false);

  GatewayConfig copyWith({String? baseUrl, String? token}) =>
      GatewayConfig(baseUrl: baseUrl ?? this.baseUrl, token: token ?? this.token);
}

/// Keystore-backed storage for the one secret the app holds.
///
/// The Flutter app never stores a Hermes API key or VPS credential — only the bearer token
/// for our own gateway, and that token is scoped to this app's use (docs/SECURITY.md).
class SecureConfigStore {
  SecureConfigStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            );

  final FlutterSecureStorage _storage;

  static const _baseUrlKey = 'gateway_base_url';
  static const _tokenKey = 'gateway_token';

  Future<GatewayConfig> read() async {
    try {
      final baseUrl = await _storage.read(key: _baseUrlKey) ?? '';
      final token = await _storage.read(key: _tokenKey);
      return GatewayConfig(baseUrl: baseUrl, token: token);
    } catch (_) {
      // A Keystore reset (factory reset, biometric change) makes old values unreadable.
      return const GatewayConfig(baseUrl: '');
    }
  }

  Future<void> write(GatewayConfig config) async {
    await _storage.write(key: _baseUrlKey, value: config.baseUrl);
    final token = config.token;
    if (token == null || token.isEmpty) {
      await _storage.delete(key: _tokenKey);
    } else {
      await _storage.write(key: _tokenKey, value: token);
    }
  }

  Future<void> clear() async {
    await _storage.delete(key: _baseUrlKey);
    await _storage.delete(key: _tokenKey);
  }
}

/// Holds the gateway configuration in memory and mirrors it to secure storage.
class GatewayConfigController extends StateNotifier<GatewayConfig> {
  GatewayConfigController(this._store)
      : super(const GatewayConfig(baseUrl: ''));

  final SecureConfigStore _store;

  Future<void> load() async {
    state = await _store.read();
  }

  Future<void> save({required String baseUrl, required String token}) async {
    final normalised = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final next = GatewayConfig(baseUrl: normalised, token: token.trim());
    await _store.write(next);
    state = next;
  }

  Future<void> clear() async {
    await _store.clear();
    state = const GatewayConfig(baseUrl: '');
  }
}

final secureConfigStoreProvider = Provider<SecureConfigStore>((ref) {
  return SecureConfigStore();
});

final gatewayConfigProvider =
    StateNotifierProvider<GatewayConfigController, GatewayConfig>((ref) {
  final controller = GatewayConfigController(ref.watch(secureConfigStoreProvider));
  unawaited(controller.load());
  return controller;
});
