import 'package:flutter/material.dart';

import 'dart:async';

import '../../core/protocol/arc_protocol.dart';
import '../assistant/assistant_state_machine.dart';
import '../reactor/application/reactor_controller.dart';
import '../reactor/data/arc_ble_transport.dart';
import '../reactor/domain/power_model.dart';
import '../reactor/domain/reactor_settings.dart';
import 'arc_theme.dart';

/// Module B: Arc Reactor control.
///
/// Every control works offline: scanning, connecting, colour, presets, brightness, speed and
/// LED count are all local operations. Nothing here requires the network.
class ReactorControlScreen extends StatefulWidget {
  const ReactorControlScreen({
    super.key,
    required this.controller,
    required this.onSettingsChanged,
  });

  final ReactorController controller;
  final Future<void> Function(ReactorSettings settings) onSettingsChanged;

  @override
  State<ReactorControlScreen> createState() => _ReactorControlScreenState();
}

class _ReactorControlScreenState extends State<ReactorControlScreen> {
  late ReactorState _state;
  StreamSubscription<ReactorState>? _stateSub;

  /// Local draft values so dragging a slider does not write to BLE on every pixel.
  late int _draftBrightness;
  late int _draftLedCount;
  late int _draftSpeed;

  /// Debounce timer for slider commits.
  bool _commitScheduled = false;

  @override
  void initState() {
    super.initState();
    _state = widget.controller.snapshot;
    _draftBrightness = _state.settings.brightness;
    _draftLedCount = _state.settings.ledCount;
    _draftSpeed = _state.settings.speed;
    // StateNotifier exposes state changes as a stream, not addListener.
    _stateSub = widget.controller.stream.listen((next) => _onControllerState(next));
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    super.dispose();
  }

  void _onControllerState(ReactorState next) {
    if (!mounted) return;
    setState(() {
      _state = next;
      // Adopt externally-changed settings (e.g. a reload) but never fight the user's drag.
      if (!_commitScheduled) {
        _draftBrightness = _state.settings.brightness;
        _draftLedCount = _state.settings.ledCount;
        _draftSpeed = _state.settings.speed;
      }
    });
  }

  Future<void> _commit(ReactorSettings settings) async {
    _commitScheduled = true;
    try {
      await widget.onSettingsChanged(settings);
    } finally {
      _commitScheduled = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _state.settings;
    final estimate = PowerModel.standard.estimate(
      ledCount: _draftLedCount,
      brightness: _draftBrightness,
    );

    return Scaffold(
      backgroundColor: ArcTheme.background,
      appBar: AppBar(
        backgroundColor: ArcTheme.background,
        elevation: 0,
        title: const Text(
          'ARC REACTOR',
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
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 40),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ---- live preview ------------------------------------------------
              Center(
                child: ArcReactorPreview(
                  mode: _state.mode,
                  ledCount: _draftLedCount,
                  brightness: _draftBrightness,
                  size: 170,
                ),
              ),
              const SizedBox(height: 8),
              Center(
                child: Text(
                  _state.linkLabel,
                  key: const Key('control-link-label'),
                  style: TextStyle(
                    color: _state.isConnected
                        ? ArcTheme.green
                        : (_state.link == LinkStatus.error
                            ? ArcTheme.red
                            : ArcTheme.textMuted),
                    fontSize: 11,
                    letterSpacing: 3,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 22),

              _SectionCard(
                title: 'DEVICE',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_state.isConnected) ...[
                      _KeyValue('Name', _state.deviceName ?? 'Unknown'),
                      _KeyValue(
                        'Protocol',
                        'v${_state.status?.protocolVersion ?? kProtocolVersion}',
                      ),
                      _KeyValue(
                        'Firmware LEDs',
                        '${_state.status?.ledCount ?? _draftLedCount}',
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        key: const Key('disconnect-button'),
                        onPressed: () => widget.controller.disconnect(),
                        icon: const Icon(Icons.link_off_rounded, size: 16),
                        label: const Text('DISCONNECT'),
                      ),
                    ] else ...[
                      if (_state.scanResults.isEmpty)
                        const Text(
                          'No reactors found yet. Scan while the reactor is powered '
                          'and within range.',
                          style: TextStyle(color: ArcTheme.textSecondary, fontSize: 12),
                        ),
                      for (final device in _state.scanResults)
                        ListTile(
                          key: Key('scan-result-${device.id}'),
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          leading: const Icon(Icons.bluetooth_searching_rounded,
                              color: ArcTheme.cyan, size: 18),
                          title: Text(
                            device.name,
                            style: const TextStyle(
                              color: ArcTheme.textPrimary,
                              fontSize: 13,
                            ),
                          ),
                          subtitle: Text(
                            device.id,
                            style: const TextStyle(
                              color: ArcTheme.textMuted,
                              fontSize: 10,
                            ),
                          ),
                          trailing: TextButton(
                            onPressed: () => widget.controller.connect(device),
                            child: const Text('CONNECT'),
                          ),
                        ),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        key: const Key('scan-button'),
                        onPressed: _state.isScanning
                            ? null
                            : () async {
                                try {
                                  await widget.controller.scan();
                                } on BleException catch (error) {
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Scan failed: ${error.code}. Check that '
                                        'Bluetooth is on and permissions are granted.',
                                      ),
                                      backgroundColor: ArcTheme.red,
                                    ),
                                  );
                                }
                              },
                        style: FilledButton.styleFrom(
                          backgroundColor: ArcTheme.cyanDim,
                          foregroundColor: ArcTheme.textPrimary,
                        ),
                        icon: _state.isScanning
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: ArcTheme.textPrimary,
                                ),
                              )
                            : const Icon(Icons.search_rounded, size: 16),
                        label: Text(_state.isScanning ? 'SCANNING…' : 'SCAN'),
                      ),
                    ],
                    if (_state.lastError != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _state.lastError!,
                        key: const Key('control-error'),
                        style: const TextStyle(color: ArcTheme.red, fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 14),
              _SectionCard(
                title: 'ANIMATION PRESET',
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final mode in ArcMode.values)
                      _ModeChip(
                        mode: mode,
                        selected: _state.mode == mode,
                        onTap: () => widget.controller.setMode(mode),
                      ),
                  ],
                ),
              ),

              const SizedBox(height: 14),
              _SectionCard(
                title: 'CONFIGURATION',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _SliderRow(
                      label: 'BRIGHTNESS',
                      value: _draftBrightness,
                      max: PowerModel.standard.maxBrightness.toDouble(),
                      sliderKey: const Key('brightness-slider'),
                      onChanged: (value) {
                        setState(() => _draftBrightness = value.round());
                      },
                      onCommit: () {
                        final next = settings.copyWith(brightness: _draftBrightness);
                        _commit(next);
                      },
                    ),
                    _SliderRow(
                      label: 'LED COUNT',
                      value: _draftLedCount,
                      max: kMaxLeds.toDouble(),
                      sliderKey: const Key('led-count-slider'),
                      onChanged: (value) {
                        setState(() => _draftLedCount = value.round());
                      },
                      onCommit: () {
                        final next = settings.copyWith(ledCount: _draftLedCount);
                        _commit(next);
                      },
                    ),
                    _SliderRow(
                      label: 'ANIMATION SPEED',
                      value: _draftSpeed,
                      max: 255,
                      sliderKey: const Key('speed-slider'),
                      onChanged: (value) {
                        setState(() => _draftSpeed = value.round());
                      },
                      onCommit: () {
                        final next = settings.copyWith(speed: _draftSpeed);
                        _commit(next);
                      },
                    ),
                    const SizedBox(height: 6),
                    _PowerMeter(estimate: estimate),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('save-config-button'),
                            onPressed: () => _commit(settings.copyWith(
                              brightness: _draftBrightness,
                              ledCount: _draftLedCount,
                              speed: _draftSpeed,
                            )),
                            icon: const Icon(Icons.save_rounded, size: 16),
                            label: const Text('SAVE'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('restore-defaults-button'),
                            onPressed: () async {
                              await _commit(ReactorSettings.defaults);
                              setState(() {
                                _draftBrightness = ReactorSettings.defaults.brightness;
                                _draftLedCount = ReactorSettings.defaults.ledCount;
                                _draftSpeed = ReactorSettings.defaults.speed;
                              });
                            },
                            icon: const Icon(Icons.settings_backup_restore_rounded,
                                size: 16),
                            label: const Text('DEFAULTS'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 14),
              _SectionCard(
                title: 'TEST',
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('test-animation-button'),
                        onPressed: _state.isConnected
                            ? () => widget.controller.setMode(ArcMode.notification)
                            : null,
                        icon: const Icon(Icons.flash_on_rounded, size: 16),
                        label: const Text('FLASH'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('ping-button'),
                        onPressed:
                            _state.isConnected ? () => widget.controller.ping() : null,
                        icon: const Icon(Icons.network_ping_rounded, size: 16),
                        label: const Text('PING'),
                      ),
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

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ArcTheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ArcTheme.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: ArcTheme.caption),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

class _KeyValue extends StatelessWidget {
  const _KeyValue(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(color: ArcTheme.textSecondary, fontSize: 12),
          ),
          const Spacer(),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
              style: ArcTheme.telemetry.copyWith(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.mode,
    required this.selected,
    required this.onTap,
  });

  final ArcMode mode;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = ArcTheme.colorForMode(mode);
    return InkWell(
      key: Key('mode-chip-${mode.name}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.18) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? color : ArcTheme.outline,
            width: selected ? 1.4 : 1,
          ),
        ),
        child: Text(
          mode.label.toUpperCase(),
          style: TextStyle(
            color: selected ? color : ArcTheme.textSecondary,
            fontSize: 10,
            letterSpacing: 1.1,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.max,
    required this.onChanged,
    required this.onCommit,
    required this.sliderKey,
  });

  final String label;
  final int value;
  final double max;
  final ValueChanged<double> onChanged;
  final VoidCallback onCommit;
  final Key sliderKey;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(label, style: ArcTheme.caption),
            const Spacer(),
            Text('$value', style: ArcTheme.telemetry.copyWith(fontSize: 12)),
          ],
        ),
        Slider(
          key: sliderKey,
          value: value.clamp(0, max).toDouble(),
          max: max,
          onChanged: onChanged,
          onChangeEnd: (_) => onCommit(),
        ),
      ],
    );
  }
}

/// Shows the worst-case current draw and warns before the user saves something unsafe.
class _PowerMeter extends StatelessWidget {
  const _PowerMeter({required this.estimate});

  final PowerEstimate estimate;

  @override
  Widget build(BuildContext context) {
    final safe = estimate.isSafe;
    final color = safe ? ArcTheme.green : ArcTheme.red;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(
            safe ? Icons.bolt_rounded : Icons.warning_amber_rounded,
            size: 15,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '~${estimate.milliamps.round()} mA worst case · '
              '${estimate.watts.toStringAsFixed(1)} W'
              '${safe ? '' : ' · EXCEEDS BUDGET'}',
              key: const Key('power-meter'),
              style: TextStyle(color: color, fontSize: 11, letterSpacing: 0.2),
            ),
          ),
        ],
      ),
    );
  }
}
