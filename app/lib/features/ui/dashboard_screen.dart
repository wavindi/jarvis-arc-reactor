import 'package:flutter/material.dart';

import '../../core/protocol/arc_protocol.dart';
import '../reactor/application/reactor_controller.dart';
import 'arc_theme.dart';

/// Module A: the home dashboard.
///
/// Pure presentation: it renders whatever state it is given and never talks to BLE, HTTP or
/// speech itself. That keeps it trivially testable with widget tests and means a subsystem
/// failure can only ever change what is displayed, never crash the screen.
class DashboardScreen extends StatelessWidget {
  const DashboardScreen({
    super.key,
    required this.reactor,
    required this.hermesStatus,
    required this.hermesReachable,
    required this.phoneBattery,
    required this.isCharging,
    required this.online,
    required this.onMicPressed,
    required this.onMicReleased,
    required this.onOpenControls,
    this.voiceStageLabel,
    this.replyPreview,
    this.onStopSpeaking,
  });

  final ReactorState reactor;
  final String hermesStatus;
  final bool hermesReachable;
  final int phoneBattery;
  final bool isCharging;
  final bool online;

  /// Push-to-talk callbacks. Press starts capture, release ends it (spec §5 Module C).
  final VoidCallback onMicPressed;
  final VoidCallback onMicReleased;
  final VoidCallback onOpenControls;

  final String? voiceStageLabel;
  final String? replyPreview;
  final VoidCallback? onStopSpeaking;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: ArcTheme.background,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Header(
                hermesReachable: hermesReachable,
                online: online,
                onOpenControls: onOpenControls,
              ),
              const SizedBox(height: 24),
              Center(
                child: ArcReactorPreview(
                  mode: reactor.mode,
                  ledCount: reactor.settings.ledCount,
                  brightness: reactor.settings.brightness,
                  size: 240,
                ),
              ),
              const SizedBox(height: 20),
              Center(
                child: Text(
                  reactor.mode.label.toUpperCase(),
                  key: const Key('dashboard-mode'),
                  style: TextStyle(
                    color: ArcTheme.colorForMode(reactor.mode),
                    fontSize: 13,
                    letterSpacing: 4,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (replyPreview != null && replyPreview!.isNotEmpty) ...[
                const SizedBox(height: 18),
                _ReplyCard(
                  reply: replyPreview!,
                  onStop: onStopSpeaking,
                ),
              ],
              const SizedBox(height: 24),
              _StatusGrid(
                reactor: reactor,
                hermesStatus: hermesStatus,
                phoneBattery: phoneBattery,
                isCharging: isCharging,
                online: online,
              ),
              const SizedBox(height: 28),
              _MicButton(
                mode: reactor.mode,
                stageLabel: voiceStageLabel,
                online: online,
                onPressed: onMicPressed,
                onReleased: onMicReleased,
              ),
              const SizedBox(height: 16),
              Center(
                child: Text(
                  online
                      ? 'Hold to speak · release to send'
                      : 'Offline — reactor control works, Hermes does not',
                  key: const Key('dashboard-hint'),
                  style: const TextStyle(
                    color: ArcTheme.textMuted,
                    fontSize: 12,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.hermesReachable,
    required this.online,
    required this.onOpenControls,
  });

  final bool hermesReachable;
  final bool online;
  final VoidCallback onOpenControls;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'JARVIS',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                letterSpacing: 6,
                color: ArcTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'ARC REACTOR INTERFACE',
              style: ArcTheme.caption.copyWith(fontSize: 10),
            ),
          ],
        ),
        const Spacer(),
        IconButton(
          key: const Key('open-controls'),
          onPressed: onOpenControls,
          icon: const Icon(Icons.tune_rounded, color: ArcTheme.cyan),
          tooltip: 'Reactor controls',
        ),
      ],
    );
  }
}

class _ReplyCard extends StatelessWidget {
  const _ReplyCard({required this.reply, this.onStop});

  final String reply;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ArcTheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ArcTheme.outline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.graphic_eq_rounded, color: ArcTheme.cyan, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              reply,
              key: const Key('dashboard-reply'),
              style: const TextStyle(
                color: ArcTheme.textPrimary,
                fontSize: 14,
                height: 1.45,
              ),
            ),
          ),
          if (onStop != null)
            IconButton(
              onPressed: onStop,
              icon: const Icon(Icons.stop_circle_outlined, size: 18),
              color: ArcTheme.textSecondary,
              tooltip: 'Stop speaking',
            ),
        ],
      ),
    );
  }
}

class _StatusGrid extends StatelessWidget {
  const _StatusGrid({
    required this.reactor,
    required this.hermesStatus,
    required this.phoneBattery,
    required this.isCharging,
    required this.online,
  });

  final ReactorState reactor;
  final String hermesStatus;
  final int phoneBattery;
  final bool isCharging;
  final bool online;

  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[
      StatusTile(
        key: const Key('tile-hermes'),
        label: 'HERMES',
        value: hermesStatus,
        tone: _linkTone(hermesStatus),
        icon: Icons.hub_rounded,
      ),
      StatusTile(
        key: const Key('tile-bluetooth'),
        label: 'BLUETOOTH',
        value: reactor.hasBluetooth ? 'ENABLED' : 'UNKNOWN',
        tone: StatusTone.neutral,
        icon: Icons.bluetooth_rounded,
      ),
      StatusTile(
        key: const Key('tile-reactor'),
        label: 'ARC REACTOR',
        value: reactor.linkLabel,
        tone: _linkTone(reactor.linkLabel),
        icon: Icons.circle_outlined,
      ),
      StatusTile(
        key: const Key('tile-animation'),
        label: 'ANIMATION',
        value: reactor.mode.label.toUpperCase(),
        tone: StatusTone.info,
        icon: Icons.animation_rounded,
      ),
      StatusTile(
        key: const Key('tile-brightness'),
        label: 'BRIGHTNESS',
        value: '${reactor.settings.brightness} / 255',
        tone: StatusTone.neutral,
        icon: Icons.brightness_6_rounded,
      ),
      StatusTile(
        key: const Key('tile-battery'),
        label: 'PHONE BATTERY',
        value: isCharging ? '$phoneBattery% ↑' : '$phoneBattery%',
        tone: phoneBattery <= 15 ? StatusTone.warning : StatusTone.neutral,
        icon: isCharging ? Icons.battery_charging_full_rounded : Icons.battery_5_bar_rounded,
      ),
      StatusTile(
        key: const Key('tile-internet'),
        label: 'INTERNET',
        value: online ? 'CONNECTED' : 'OFFLINE',
        tone: online ? StatusTone.good : StatusTone.warning,
        icon: online ? Icons.wifi_rounded : Icons.wifi_off_rounded,
      ),
      StatusTile(
        key: const Key('tile-voice'),
        label: 'VOICE',
        value: reactor.voiceLabel,
        tone: StatusTone.info,
        icon: Icons.mic_rounded,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth > 520 ? 3 : 2;
        final spacing = 10.0;
        final width =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final tile in tiles) SizedBox(width: width, child: tile),
          ],
        );
      },
    );
  }

  static StatusTone _linkTone(String value) {
    final upper = value.toUpperCase();
    if (upper.contains('CONNECTED') && !upper.contains('DISCONNECTED')) {
      return StatusTone.good;
    }
    if (upper.contains('RECONNECTING') || upper.contains('CONNECTING')) {
      return StatusTone.warning;
    }
    if (upper.contains('OFFLINE')) return StatusTone.warning;
    if (upper.contains('ERROR') || upper.contains('FAILED')) {
      return StatusTone.error;
    }
    return StatusTone.neutral;
  }
}

enum StatusTone { good, warning, error, info, neutral }

class StatusTile extends StatelessWidget {
  const StatusTile({
    super.key,
    required this.label,
    required this.value,
    required this.tone,
    required this.icon,
  });

  final String label;
  final String value;
  final StatusTone tone;
  final IconData icon;

  Color get _toneColor => switch (tone) {
        StatusTone.good => ArcTheme.green,
        StatusTone.warning => ArcTheme.amber,
        StatusTone.error => ArcTheme.red,
        StatusTone.info => ArcTheme.cyan,
        StatusTone.neutral => ArcTheme.textSecondary,
      };

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      decoration: BoxDecoration(
        color: ArcTheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ArcTheme.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 12, color: ArcTheme.textMuted),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  label,
                  style: ArcTheme.caption,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: _toneColor,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: _toneColor.withValues(alpha: 0.6),
                      blurRadius: 6,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  value,
                  style: ArcTheme.telemetry.copyWith(color: _toneColor, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MicButton extends StatefulWidget {
  const _MicButton({
    required this.mode,
    required this.online,
    required this.onPressed,
    required this.onReleased,
    this.stageLabel,
  });

  final ArcMode mode;
  final bool online;
  final VoidCallback onPressed;
  final VoidCallback onReleased;
  final String? stageLabel;

  @override
  State<_MicButton> createState() => _MicButtonState();
}

class _MicButtonState extends State<_MicButton> {
  bool _held = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.mode == ArcMode.listening ||
        widget.mode == ArcMode.thinking ||
        widget.mode == ArcMode.speaking;
    final color = active
        ? ArcTheme.colorForMode(widget.mode)
        : (widget.online ? ArcTheme.cyan : ArcTheme.textMuted);

    return GestureDetector(
      key: const Key('mic-button'),
      onTapDown: (_) {
        _held = true;
        widget.onPressed();
      },
      onTapUp: (_) {
        _held = false;
        widget.onReleased();
      },
      onTapCancel: () {
        if (_held) {
          _held = false;
          widget.onReleased();
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        height: 66,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              color.withValues(alpha: active ? 0.30 : 0.14),
              ArcTheme.surface,
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: color.withValues(alpha: active ? 0.9 : 0.35),
            width: active ? 1.6 : 1,
          ),
          boxShadow: [
            if (active)
              BoxShadow(
                color: color.withValues(alpha: 0.28),
                blurRadius: 24,
                spreadRadius: 1,
              ),
          ],
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              active ? Icons.graphic_eq_rounded : Icons.mic_rounded,
              color: color,
              size: 24,
            ),
            const SizedBox(width: 12),
            Text(
              widget.stageLabel ??
                  (widget.online ? 'HOLD TO SPEAK' : 'HERMES OFFLINE'),
              style: TextStyle(
                color: color,
                fontSize: 13,
                letterSpacing: 2.4,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
