/// Reactor power model (spec §3).
///
/// The single place that answers "is this brightness/led-count combination safe?". Both the
/// settings screen and the BLE write path consult it, so the app can never command a
/// configuration the firmware would reject — and the user sees *why* before flashing.
library;

class PowerEstimate {
  const PowerEstimate({
    required this.milliamps,
    required this.watts,
    required this.bySafeBudget,
    required this.byBrightnessCap,
  });

  /// Worst-case current draw with every LED at full white at the configured brightness.
  final double milliamps;

  /// Power at the nominal 5 V LED supply.
  final double watts;

  /// Whether the estimate is within the configured current budget.
  final bool bySafeBudget;

  /// Whether brightness is within the configured cap.
  final bool byBrightnessCap;

  bool get isSafe => bySafeBudget && byBrightnessCap;
}

/// Encodes the safety limits. Defaults are deliberately conservative for a wearable.
class PowerModel {
  const PowerModel({
    this.milliampsPerLedAtFullWhite = 60.0,
    this.ledSupplyVolts = 5.0,
    this.maxCurrentMilliamps = 1500.0,
    this.maxBrightness = 200,
  });

  /// WS2812B draws ~60 mA per LED at full white (datasheet worst case).
  final double milliampsPerLedAtFullWhite;
  final double ledSupplyVolts;

  /// Budget shared with the MCU and battery electronics. 1500 mA keeps a small LiPo and
  /// the XIAO's regulator inside safe limits.
  final double maxCurrentMilliamps;

  /// Hard cap imposed by the app (firmware enforces its own, lower, absolute limit).
  final int maxBrightness;

  static const PowerModel standard = PowerModel();

  PowerEstimate estimate({required int ledCount, required int brightness}) {
    final clampedBrightness = brightness.clamp(0, 255);
    final perLed = milliampsPerLedAtFullWhite * (clampedBrightness / 255.0);
    final milliamps = perLed * ledCount;
    return PowerEstimate(
      milliamps: milliamps,
      watts: (milliamps / 1000.0) * ledSupplyVolts,
      bySafeBudget: milliamps <= maxCurrentMilliamps,
      byBrightnessCap: brightness <= maxBrightness,
    );
  }

  /// The highest led count that stays inside the current budget at [brightness].
  int maxSafeLedCount({required int brightness}) {
    final clampedBrightness = brightness.clamp(1, 255);
    final perLed = milliampsPerLedAtFullWhite * (clampedBrightness / 255.0);
    if (perLed <= 0) return 0;
    return (maxCurrentMilliamps / perLed).floor();
  }

  /// The highest brightness that stays inside the current budget for [ledCount].
  int maxSafeBrightness({required int ledCount}) {
    if (ledCount <= 0) return maxBrightness;
    final allowed = maxCurrentMilliamps / (milliampsPerLedAtFullWhite * ledCount);
    final value = (allowed * 255).floor();
    return value.clamp(0, maxBrightness);
  }
}
