import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jarvis_arc/core/protocol/arc_protocol.dart';
import 'package:jarvis_arc/features/reactor/domain/power_model.dart';
import 'package:jarvis_arc/features/reactor/domain/reactor_settings.dart';
import 'package:jarvis_arc/features/reactor/domain/settings_controller.dart';

void main() {
  group('PowerModel', () {
    const model = PowerModel.standard;

    test('estimates worst-case current at full white', () {
      // 24 LEDs * 60 mA = 1440 mA at brightness 255.
      final estimate = model.estimate(ledCount: 24, brightness: 255);
      expect(estimate.milliamps, closeTo(1440, 1));
      expect(estimate.watts, closeTo(7.2, 0.05));
    });

    test('scales linearly with brightness', () {
      final full = model.estimate(ledCount: 24, brightness: 255);
      final half = model.estimate(ledCount: 24, brightness: 128);
      expect(half.milliamps, closeTo(full.milliamps * 128 / 255, 1));
    });

    test('flags a configuration over the current budget', () {
      // 60 LEDs at full white = 3600 mA, far over the 1500 mA budget.
      final estimate = model.estimate(ledCount: 60, brightness: 255);
      expect(estimate.bySafeBudget, isFalse);
      expect(estimate.isSafe, isFalse);
    });

    test('flags brightness above the app cap', () {
      final estimate = model.estimate(ledCount: 12, brightness: 255);
      expect(estimate.byBrightnessCap, isFalse);
    });

    test('a small install at default brightness is safe', () {
      final estimate = model.estimate(ledCount: 24, brightness: 90);
      expect(estimate.isSafe, isTrue);
      expect(estimate.milliamps, lessThan(1500));
    });

    test('reports the largest safe led count for a brightness', () {
      // 1500 / (60 * 1.0) = 25 at full brightness.
      expect(model.maxSafeLedCount(brightness: 255), 25);
      // At half brightness roughly twice as many LEDs fit.
      expect(model.maxSafeLedCount(brightness: 128), greaterThan(45));
    });

    test('reports the highest safe brightness for an led count', () {
      final brightness = model.maxSafeBrightness(ledCount: 24);
      final estimate = model.estimate(ledCount: 24, brightness: brightness);
      expect(estimate.bySafeBudget, isTrue);
      expect(brightness, lessThanOrEqualTo(model.maxBrightness));
    });

    test('zero brightness draws no current', () {
      final estimate = model.estimate(ledCount: 100, brightness: 0);
      expect(estimate.milliamps, 0);
      expect(estimate.isSafe, isTrue);
    });
  });

  group('ReactorSettings', () {
    test('defaults are conservative and valid', () {
      const settings = ReactorSettings.defaults;
      expect(settings.ledCount, inInclusiveRange(1, 300));
      expect(settings.brightness, lessThanOrEqualTo(PowerModel.standard.maxBrightness));
      expect(settings.powerEstimate.isSafe, isTrue);
      expect(settings.mode, ArcMode.standby);
    });

    test('copyWith preserves untouched fields', () {
      const settings = ReactorSettings.defaults;
      final updated = settings.copyWith(brightness: 42);
      expect(updated.brightness, 42);
      expect(updated.ledCount, settings.ledCount);
      expect(updated.mode, settings.mode);
    });

    test('validation rejects unsafe and out-of-range values', () {
      expect(
        ReactorSettings.defaults.copyWith(ledCount: 0).validate(),
        isNotEmpty,
        reason: 'led count must be at least 1',
      );
      expect(
        ReactorSettings.defaults.copyWith(brightness: 255).validate(),
        isNotEmpty,
        reason: 'brightness above the cap must be rejected',
      );
      expect(
        ReactorSettings.defaults.copyWith(ledCount: 300).validate(),
        isNotEmpty,
        reason: 'led count over the safe budget must be rejected',
      );
      expect(ReactorSettings.defaults.validate(), isEmpty);
    });

    test('json round-trip preserves every field', () {
      final settings = ReactorSettings.defaults.copyWith(
        ledCount: 16,
        brightness: 120,
        speed: 200,
        mode: ArcMode.thinking,
        deviceId: 'dev-xyz',
        deviceName: 'Arc Reactor',
      );
      final restored = ReactorSettings.fromJson(settings.toJson());
      expect(restored.ledCount, 16);
      expect(restored.brightness, 120);
      expect(restored.speed, 200);
      expect(restored.mode, ArcMode.thinking);
      expect(restored.deviceId, 'dev-xyz');
      expect(restored.deviceName, 'Arc Reactor');
    });

    test('fromJson tolerates a partial/legacy map', () {
      final restored = ReactorSettings.fromJson({'ledCount': 12});
      expect(restored.ledCount, 12);
      expect(restored.brightness, ReactorSettings.defaults.brightness);
      expect(restored.validate(), isEmpty);
    });
  });

  group('ProviderScope wiring', () {
    test('settings controller updates and validates asynchronously', () async {
      final container = ProviderContainer(
        overrides: [settingsStoreProvider.overrideWithValue(MemorySettingsStore())],
      );
      addTearDown(container.dispose);
      final controller = container.read(reactorSettingsProvider.notifier);

      await controller.load();
      await controller.setLedCount(20);
      expect(container.read(reactorSettingsProvider).ledCount, 20);

      await controller.setBrightness(150);
      expect(container.read(reactorSettingsProvider).brightness, 150);

      // An unsafe brightness is clamped rather than accepted.
      await controller.setBrightness(9999);
      final brightness = container.read(reactorSettingsProvider).brightness;
      expect(brightness, lessThanOrEqualTo(PowerModel.standard.maxBrightness));
    });
  });
}
