import 'package:flutter_test/flutter_test.dart';
import 'package:jarvis_arc/core/protocol/arc_protocol.dart';
import 'package:jarvis_arc/features/assistant/assistant_state_machine.dart';

void main() {
  /// Controllable clock: the state machine takes `now` so tests never sleep.
  late DateTime clock;
  late AssistantStateMachine machine;

  setUp(() {
    clock = DateTime(2026, 1, 1, 12);
    machine = AssistantStateMachine(now: () => clock);
  });

  void advance(Duration duration) => clock = clock.add(duration);

  group('priority arbitration between stable states', () {
    test('higher priority pre-empts a lower one', () {
      machine.propose(ArcMode.charging);
      expect(machine.displayedMode, ArcMode.charging);

      machine.propose(ArcMode.lowBattery);
      expect(machine.displayedMode, ArcMode.lowBattery);
    });

    test('lower priority does not pre-empt a higher one', () {
      machine.propose(ArcMode.lowBattery);
      machine.propose(ArcMode.charging);
      // lowBattery(50) > charging(10): the warning keeps showing.
      expect(machine.displayedMode, ArcMode.lowBattery);
    });

    test('error outranks everything else', () {
      machine.propose(ArcMode.lowBattery);
      machine.propose(ArcMode.error);
      expect(machine.displayedMode, ArcMode.error);
    });
  });

  group('temporary states', () {
    test('notification shows when idle, then reverts to the previous stable state', () {
      machine.propose(ArcMode.charging);
      machine.propose(ArcMode.notification);
      expect(machine.displayedMode, ArcMode.notification);

      advance(const Duration(milliseconds: 950));
      expect(machine.displayedMode, ArcMode.charging);
    });

    test('tick reports the reverted mode once the timer expires', () {
      machine.propose(ArcMode.lowBattery);
      machine.propose(ArcMode.success);

      expect(machine.tick(), isNull, reason: 'still within duration');

      advance(const Duration(milliseconds: 1450));
      final decision = machine.tick();
      expect(decision, isNotNull);
      expect(decision!.mode, ArcMode.lowBattery);
    });

    test('a notification does NOT interrupt a live voice turn', () {
      machine.trigger(StateTrigger.voiceStart);
      machine.trigger(StateTrigger.notification);
      // Spec §6: low-priority events must not interrupt important assistant states.
      expect(machine.displayedMode, ArcMode.listening);
    });

    test('an error DOES interrupt a live voice turn', () {
      machine.trigger(StateTrigger.voiceStart);
      machine.trigger(StateTrigger.error);
      expect(machine.displayedMode, ArcMode.error);
    });
  });

  group('voice lifecycle', () {
    test('push-to-talk advances listening -> thinking -> speaking -> standby', () {
      expect(machine.displayedMode, ArcMode.standby);
      expect(machine.isVoiceActive, isFalse);

      expect(machine.trigger(StateTrigger.voiceStart).mode, ArcMode.listening);
      expect(machine.isVoiceActive, isTrue);

      expect(machine.trigger(StateTrigger.voiceCaptured).mode, ArcMode.thinking);
      expect(machine.trigger(StateTrigger.voiceSpeaking).mode, ArcMode.speaking);

      expect(machine.trigger(StateTrigger.voiceStop).mode, ArcMode.standby);
      expect(machine.isVoiceActive, isFalse);
    });

    test('voice stages advance in order despite the priority table', () {
      // listening(40) outranks thinking(30), yet thinking must be reachable — a raw
      // priority comparison would deadlock the turn at LISTENING.
      machine.trigger(StateTrigger.voiceStart);
      machine.trigger(StateTrigger.voiceThinking);
      expect(machine.displayedMode, ArcMode.thinking);
    });

    test('starting a voice turn clears a stale flash', () {
      machine.propose(ArcMode.notification);
      machine.propose(ArcMode.listening);
      expect(machine.displayedMode, ArcMode.listening);
      expect(machine.hasActiveTemporary, isFalse);
    });
  });

  group('BLE disconnect handling', () {
    test('keeps the current animation during the grace window', () {
      machine.propose(ArcMode.speaking);
      machine.trigger(StateTrigger.bleDisconnected);

      advance(const Duration(seconds: 10));
      expect(machine.displayedMode, ArcMode.speaking);
      expect(machine.isBleLinkDown, isTrue);
    });

    test('falls back to OFFLINE after the grace period', () {
      machine.propose(ArcMode.speaking);
      machine.trigger(StateTrigger.bleDisconnected);

      advance(const Duration(seconds: 31));
      expect(machine.displayedMode, ArcMode.offline);
    });

    test('reconnecting resumes the stable state', () {
      machine.propose(ArcMode.speaking);
      machine.trigger(StateTrigger.bleDisconnected);
      advance(const Duration(seconds: 31));
      expect(machine.displayedMode, ArcMode.offline);

      machine.markBleConnected();
      expect(machine.displayedMode, ArcMode.speaking);
    });
  });

  group('phone events', () {
    test('low battery maps to the warning animation', () {
      expect(machine.trigger(StateTrigger.lowBattery).mode, ArcMode.lowBattery);
    });

    test('charging maps to the charging animation', () {
      expect(machine.trigger(StateTrigger.charging).mode, ArcMode.charging);
    });

    test('critical error survives a low-battery event', () {
      machine.propose(ArcMode.error);
      machine.trigger(StateTrigger.lowBattery);
      // error is temporary and outranks lowBattery for its duration.
      expect(machine.displayedMode, ArcMode.error);
    });

    test('reset returns everything to standby', () {
      machine.propose(ArcMode.error);
      machine.propose(ArcMode.notification);
      expect(machine.trigger(StateTrigger.reset).mode, ArcMode.standby);
      expect(machine.hasActiveTemporary, isFalse);
      expect(machine.isVoiceActive, isFalse);
    });
  });
}
