import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/protocol/arc_protocol.dart';

/// Design tokens. One place to change the whole look, and the only place colour literals
/// live — the spec asks for a dark surface with restrained cyan/blue accents.
class ArcTheme {
  const ArcTheme._();

  static const Color background = Color(0xFF05080F);
  static const Color surface = Color(0xFF0B1220);
  static const Color surfaceRaised = Color(0xFF121C2E);
  static const Color outline = Color(0xFF1E2D45);

  static const Color cyan = Color(0xFF22D3EE);
  static const Color cyanDim = Color(0xFF0E7490);
  static const Color blue = Color(0xFF3B82F6);
  static const Color amber = Color(0xFFF59E0B);
  static const Color red = Color(0xFFEF4444);
  static const Color green = Color(0xFF34D399);

  static const Color textPrimary = Color(0xFFE8F1FF);
  static const Color textSecondary = Color(0xFF8BA3C7);
  static const Color textMuted = Color(0xFF546A8C);

  /// Accent colour for a mode, used by both the preview and the status chips so the whole
  /// UI speaks one visual language.
  static Color colorForMode(ArcMode mode) => switch (mode) {
        ArcMode.standby => const Color(0xFF3B82F6),
        ArcMode.listening => const Color(0xFF22D3EE),
        ArcMode.thinking => const Color(0xFF6366F1),
        ArcMode.speaking => const Color(0xFF06B6D4),
        ArcMode.notification => const Color(0xFF38BDF8),
        ArcMode.success => const Color(0xFF34D399),
        ArcMode.warning => const Color(0xFFF59E0B),
        ArcMode.error => const Color(0xFFEF4444),
        ArcMode.charging => const Color(0xFF60A5FA),
        ArcMode.lowBattery => const Color(0xFFFBBF24),
        ArcMode.offline => const Color(0xFF475569),
        ArcMode.custom => const Color(0xFFA78BFA),
      };

  static ThemeData get dark {
    final base = ThemeData.dark(useMaterial3: true);
    return base.copyWith(
      scaffoldBackgroundColor: background,
      colorScheme: base.colorScheme.copyWith(
        primary: cyan,
        secondary: blue,
        surface: surface,
        error: red,
      ),
      textTheme: base.textTheme.apply(
        bodyColor: textPrimary,
        displayColor: textPrimary,
      ),
      sliderTheme: base.sliderTheme.copyWith(
        activeTrackColor: cyan,
        inactiveTrackColor: outline,
        thumbColor: cyan,
        overlayColor: cyan.withValues(alpha: 0.12),
      ),
      dividerColor: outline,
      cardTheme: const CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
      ),
    );
  }

  /// Monospaced-ish label style used for telemetry values.
  static const TextStyle telemetry = TextStyle(
    fontFeatures: [FontFeature.tabularFigures()],
    letterSpacing: 0.3,
    fontWeight: FontWeight.w600,
    color: textPrimary,
  );

  static const TextStyle caption = TextStyle(
    fontSize: 11,
    letterSpacing: 1.4,
    fontWeight: FontWeight.w600,
    color: textMuted,
  );
}

/// Paints the reactor ring itself. Pure CustomPainter so it is cheap and testable.
///
/// [segments] is the LED count: the ring is drawn as discrete emitters, which is honest
/// about how WS2812B looks and keeps the preview trustworthy.
class ArcReactorPainter extends CustomPainter {
  ArcReactorPainter({
    required this.ledCount,
    required this.color,
    required this.brightness,
    required this.phase,
    this.glow = 1.0,
  });

  final int ledCount;
  final Color color;
  final int brightness;

  /// 0..1 animation phase; drives which LEDs are lit for rotating/pulsing modes.
  final double phase;
  final double glow;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2;
    final intensity = (brightness / 255).clamp(0.0, 1.0);

    // Outer guide ring, always faintly visible so the geometry reads.
    canvas.drawCircle(
      center,
      radius * 0.92,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = ArcTheme.outline.withValues(alpha: 0.8),
    );

    final count = ledCount.clamp(1, 120);
    final ledRadius = radius * 0.055;

    for (var i = 0; i < count; i++) {
      final angle = (2 * math.pi * i / count) - math.pi / 2;
      final position = Offset(
        center.dx + radius * 0.74 * math.cos(angle),
        center.dy + radius * 0.74 * math.sin(angle),
      );

      // Per-LED lightness: a travelling highlight plus a base level set by intensity.
      final ledPhase = (i / count - phase) % 1.0;
      final highlight = math.pow(1.0 - ledPhase, 6).toDouble();
      final ledIntensity = (0.18 + 0.82 * highlight) * intensity;

      if (ledIntensity <= 0.01) continue;

      final ledColor = Color.lerp(
        ArcTheme.background,
        color,
        ledIntensity.clamp(0.0, 1.0),
      )!;

      // Bloom behind bright LEDs, cheap because it is one drawCircle per LED.
      if (ledIntensity > 0.5) {
        canvas.drawCircle(
          position,
          ledRadius * 2.1,
          Paint()
            ..color = color.withValues(alpha: 0.14 * ledIntensity * glow)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
      }

      canvas.drawCircle(position, ledRadius, Paint()..color = ledColor);
      canvas.drawCircle(
        position,
        ledRadius * 0.45,
        Paint()..color = Colors.white.withValues(alpha: 0.55 * ledIntensity),
      );
    }

    // Inner core: the signature arc-reactor triangle.
    final coreRadius = radius * 0.3;
    canvas.drawCircle(
      center,
      coreRadius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = color.withValues(alpha: 0.35 + 0.45 * intensity),
    );
    canvas.drawCircle(
      center,
      coreRadius * 0.55,
      Paint()..color = color.withValues(alpha: 0.25 + 0.5 * intensity),
    );

    final triangle = Path();
    for (var i = 0; i < 3; i++) {
      final angle = (2 * math.pi * i / 3) - math.pi / 2;
      final point = Offset(
        center.dx + coreRadius * 0.62 * math.cos(angle),
        center.dy + coreRadius * 0.62 * math.sin(angle),
      );
      if (i == 0) {
        triangle.moveTo(point.dx, point.dy);
      } else {
        triangle.lineTo(point.dx, point.dy);
      }
    }
    triangle.close();
    canvas.drawPath(
      triangle,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = Colors.white.withValues(alpha: 0.22 + 0.4 * intensity),
    );
  }

  @override
  bool shouldRepaint(ArcReactorPainter old) =>
      old.ledCount != ledCount ||
      old.color != color ||
      old.brightness != brightness ||
      old.phase != phase ||
      old.glow != glow;
}

/// Live software preview of the reactor. Runs entirely offline and mirrors the firmware's
/// own animation curves closely enough to be a meaningful preview.
class ArcReactorPreview extends StatefulWidget {
  const ArcReactorPreview({
    super.key,
    required this.mode,
    required this.ledCount,
    required this.brightness,
    this.size = 220,
  });

  final ArcMode mode;
  final int ledCount;
  final int brightness;
  final double size;

  @override
  State<ArcReactorPreview> createState() => _ArcReactorPreviewState();
}

class _ArcReactorPreviewState extends State<ArcReactorPreview>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: _durationFor(widget.mode),
    )..repeat();
  }

  /// Per-mode tempo, matching the firmware's pacing intent.
  Duration _durationFor(ArcMode mode) => switch (mode) {
        ArcMode.thinking => const Duration(milliseconds: 1400),
        ArcMode.listening => const Duration(milliseconds: 1800),
        ArcMode.speaking => const Duration(milliseconds: 1200),
        ArcMode.notification => const Duration(milliseconds: 900),
        ArcMode.error => const Duration(milliseconds: 700),
        ArcMode.charging => const Duration(milliseconds: 2600),
        ArcMode.warning || ArcMode.lowBattery => const Duration(milliseconds: 1100),
        _ => const Duration(milliseconds: 3400),
      };

  @override
  void didUpdateWidget(ArcReactorPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mode != widget.mode) {
      _controller
        ..stop()
        ..duration = _durationFor(widget.mode)
        ..repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = ArcTheme.colorForMode(widget.mode);
    return Semantics(
      label: 'Arc Reactor preview',
      value: '${widget.mode.label}, ${widget.ledCount} LEDs, '
          'brightness ${widget.brightness}',
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            // Blink modes gate on the phase; steady modes rotate continuously.
            final blinking = widget.mode == ArcMode.error ||
                widget.mode == ArcMode.warning ||
                widget.mode == ArcMode.lowBattery;
            final phase = blinking && _controller.value > 0.5
                ? 0.0
                : _controller.value;
            return CustomPaint(
              painter: ArcReactorPainter(
                ledCount: widget.ledCount,
                color: color,
                brightness: blinking && _controller.value > 0.5
                    ? (widget.brightness * 0.15).round()
                    : widget.brightness,
                phase: phase,
                glow: widget.mode == ArcMode.offline ? 0.4 : 1.0,
              ),
            );
          },
        ),
      ),
    );
  }
}
