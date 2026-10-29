import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../settings/gateway_config.dart';
import 'arc_theme.dart';

/// Settings: the only screen that touches the gateway secret.
///
/// The token is written straight to Keystore-backed storage and never echoed back into the
/// UI once saved (we show a masked placeholder instead).
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _urlController = TextEditingController();
  final _tokenController = TextEditingController();
  bool _obscure = true;
  bool _saved = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final config = ref.read(gatewayConfigProvider);
    _urlController.text = config.baseUrl;
    // Never pre-fill the token: it is a secret and the field stays blank until replaced.
    _tokenController.text = '';
  }

  @override
  void dispose() {
    _urlController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final url = _urlController.text.trim();
    final token = _tokenController.text.trim();

    // Validate before writing: an https URL is mandatory for a remote gateway.
    if (url.isEmpty) {
      setState(() => _error = 'Gateway URL is required.');
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || !uri.host.contains('.')) {
      setState(() => _error = 'Enter a full URL, e.g. https://hermes.example.com');
      return;
    }
    final isLocal = uri.host == 'localhost' ||
        uri.host == '10.0.2.2' ||
        uri.host.startsWith('192.168.') ||
        uri.host.startsWith('127.');
    if (uri.scheme != 'https' && !isLocal) {
      setState(() => _error = 'Use https:// — plaintext HTTP would expose the token.');
      return;
    }
    if (token.length < 16) {
      setState(() => _error = 'The gateway token looks too short (min 16 characters).');
      return;
    }

    await ref
        .read(gatewayConfigProvider.notifier)
        .save(baseUrl: url, token: token);
    if (!mounted) return;
    setState(() {
      _error = null;
      _saved = true;
      _tokenController.text = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(gatewayConfigProvider);

    return Scaffold(
      backgroundColor: ArcTheme.background,
      appBar: AppBar(
        backgroundColor: ArcTheme.background,
        elevation: 0,
        title: const Text(
          'SETTINGS',
          style: TextStyle(
            fontSize: 14,
            letterSpacing: 3.2,
            fontWeight: FontWeight.w700,
          ),
        ),
        iconTheme: const IconThemeData(color: ArcTheme.cyan),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: ArcTheme.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: ArcTheme.outline),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('HERMES GATEWAY', style: ArcTheme.caption),
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('gateway-url-field'),
                      controller: _urlController,
                      style: const TextStyle(color: ArcTheme.textPrimary),
                      keyboardType: TextInputType.url,
                      decoration: const InputDecoration(
                        labelText: 'Gateway URL',
                        hintText: 'https://hermes.example.com',
                        hintStyle: TextStyle(color: ArcTheme.textMuted),
                        labelStyle: TextStyle(color: ArcTheme.textSecondary),
                        enabledBorder: UnderlineInputBorder(
                          borderSide: BorderSide(color: ArcTheme.outline),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      key: const Key('gateway-token-field'),
                      controller: _tokenController,
                      obscureText: _obscure,
                      style: const TextStyle(color: ArcTheme.textPrimary),
                      decoration: InputDecoration(
                        labelText: 'Bearer token',
                        hintText: config.token != null && config.token!.isNotEmpty
                            ? '•••••••• saved — enter to replace'
                            : 'Paste the gateway token',
                        hintStyle: const TextStyle(color: ArcTheme.textMuted),
                        labelStyle:
                            const TextStyle(color: ArcTheme.textSecondary),
                        enabledBorder: const UnderlineInputBorder(
                          borderSide: BorderSide(color: ArcTheme.outline),
                        ),
                        suffixIcon: IconButton(
                          key: const Key('toggle-token-visibility'),
                          icon: Icon(
                            _obscure
                                ? Icons.visibility_off_rounded
                                : Icons.visibility_rounded,
                            size: 18,
                            color: ArcTheme.textMuted,
                          ),
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _error!,
                        key: const Key('settings-error'),
                        style: const TextStyle(color: ArcTheme.red, fontSize: 11),
                      ),
                    ],
                    if (_saved) ...[
                      const SizedBox(height: 10),
                      const Text(
                        'Saved. The token is stored in the Android Keystore.',
                        key: Key('settings-saved'),
                        style: TextStyle(color: ArcTheme.green, fontSize: 11),
                      ),
                    ],
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      key: const Key('save-gateway-button'),
                      onPressed: _save,
                      style: FilledButton.styleFrom(
                        backgroundColor: ArcTheme.cyanDim,
                        foregroundColor: ArcTheme.textPrimary,
                      ),
                      icon: const Icon(Icons.lock_rounded, size: 16),
                      label: const Text('SAVE SECURELY'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: ArcTheme.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: ArcTheme.outline),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('SECURITY', style: ArcTheme.caption),
                    const SizedBox(height: 10),
                    const Text(
                      'The app holds only the gateway bearer token. Hermes/VPS '
                      'credentials never leave the server. All traffic uses HTTPS; the '
                      'token is never written to logs.',
                      style: TextStyle(
                        color: ArcTheme.textSecondary,
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      key: const Key('clear-credentials-button'),
                      onPressed: () async {
                        await ref.read(gatewayConfigProvider.notifier).clear();
                        if (!mounted) return;
                        setState(() {
                          _urlController.text = '';
                          _tokenController.text = '';
                          _saved = false;
                        });
                      },
                      icon: const Icon(Icons.delete_outline_rounded, size: 16),
                      label: const Text('CLEAR CREDENTIALS'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
