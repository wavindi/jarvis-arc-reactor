#include "animation.h"

namespace arc {
namespace {

// Scale a colour by 0..255 (integer, no floats needed on the MCU).
inline uint8_t scale8(uint8_t value, uint8_t factor) {
  return static_cast<uint8_t>((static_cast<uint16_t>(value) * factor) / 255u);
}

inline Rgb scaled(Rgb c, uint8_t factor) {
  return Rgb{scale8(c.r, factor), scale8(c.g, factor), scale8(c.b, factor)};
}

// Triangle wave 0..255..0 over `periodMs`.
inline uint8_t breathe(uint32_t nowMs, uint32_t periodMs) {
  if (periodMs == 0) return 255;
  const uint32_t phase = nowMs % periodMs;
  const uint32_t half = periodMs / 2;
  if (phase < half) {
    return static_cast<uint8_t>((phase * 255u) / (half == 0 ? 1 : half));
  }
  return static_cast<uint8_t>(255u - ((phase - half) * 255u) / (half == 0 ? 1 : half));
}

// Speed byte 0..255 maps to a time multiplier: 128 = 1.0x (period unchanged).
uint32_t applySpeed(uint32_t basePeriodMs, uint8_t speed) {
  if (speed == 0) return basePeriodMs * 4;
  // Range: speed 1 -> 4x slower, speed 255 -> 4x faster.
  const uint32_t scaled = (basePeriodMs * 128u) / (speed == 0 ? 1 : speed);
  if (scaled < basePeriodMs / 4) return basePeriodMs / 4;
  if (scaled > basePeriodMs * 4) return basePeriodMs * 4;
  return scaled;
}

constexpr Rgb kBlue{0, 120, 255};
constexpr Rgb kCyan{0, 220, 255};
constexpr Rgb kGreen{0, 220, 120};
constexpr Rgb kAmber{255, 160, 0};
constexpr Rgb kRed{255, 30, 20};
constexpr Rgb kViolet{120, 60, 220};

}  // namespace

bool isBlankMode(Mode mode) {
  // No mode is fully blank: OFFLINE still breathes dimly so the wearer can tell the
  // reactor is alive but disconnected.
  (void)mode;
  return false;
}

uint32_t temporaryModeDurationMs(Mode mode) {
  switch (mode) {
    case Mode::Notification: return 900;
    case Mode::Success: return 1400;
    case Mode::Warning: return 2000;
    case Mode::Error: return 1800;
    default: return 0;
  }
}

Mode resolveMode(Mode current, Mode contender) {
  return modePriority(contender) > modePriority(current) ? contender : current;
}

Rgb frameColor(Mode mode, uint16_t index, uint16_t ledCount, uint32_t nowMs,
               const Config& config) {
  if (ledCount == 0) return Rgb{};
  const uint8_t brightness = config.brightness;

  switch (mode) {
    case Mode::Standby: {
      const uint8_t level = breathe(nowMs, applySpeed(4000, config.speed));
      return scaled(kBlue, scale8(brightness, scale8(level, 90)));
    }

    case Mode::Listening: {
      // Responsive cyan pulse: faster than standby and brighter.
      const uint8_t level = breathe(nowMs, applySpeed(1200, config.speed));
      return scaled(kCyan, scale8(brightness, level));
    }

    case Mode::Thinking: {
      // Rotating sweep: one bright head travelling around the ring.
      const uint16_t head =
          static_cast<uint16_t>((nowMs / 12u) % (ledCount == 0 ? 1 : ledCount));
      const uint16_t delta = index > head ? index - head : head - index;
      const uint16_t wrapped = delta > ledCount / 2 ? ledCount - delta : delta;
      if (wrapped == 0) return scaled(kCyan, brightness);
      if (wrapped == 1) return scaled(kBlue, scale8(brightness, 160));
      if (wrapped == 2) return scaled(kBlue, scale8(brightness, 60));
      return scaled(kBlue, scale8(brightness, 12));
    }

    case Mode::Speaking: {
      const uint8_t level = breathe(nowMs, applySpeed(600, config.speed));
      return scaled(kCyan, scale8(brightness, level));
    }

    case Mode::Notification: {
      // Short double flash then dark, so it reads as an alert.
      const uint32_t phase = nowMs % 900u;
      const bool on = (phase < 180u) || (phase >= 300u && phase < 480u);
      return on ? scaled(kCyan, brightness) : Rgb{};
    }

    case Mode::Success: {
      const uint32_t phase = nowMs % 1400u;
      const bool on = phase < 350u || (phase >= 600u && phase < 950u);
      return on ? scaled(kGreen, brightness) : Rgb{};
    }

    case Mode::Warning: {
      const uint8_t level = breathe(nowMs, applySpeed(1600, config.speed));
      return scaled(kAmber, scale8(brightness, level));
    }

    case Mode::Error: {
      const uint32_t phase = nowMs % 1800u;
      const bool on = phase < 150u || (phase >= 300u && phase < 450u) ||
                      (phase >= 600u && phase < 750u);
      return on ? scaled(kRed, brightness) : Rgb{};
    }

    case Mode::Charging: {
      const uint8_t level = breathe(nowMs, applySpeed(3000, config.speed));
      return scaled(kGreen, scale8(brightness, scale8(level, 120)));
    }

    case Mode::LowBattery: {
      const uint8_t level = breathe(nowMs, applySpeed(2500, config.speed));
      return scaled(kAmber, scale8(brightness, scale8(level, 80)));
    }

    case Mode::Offline: {
      // Dim violet breathing: alive but disconnected (§4).
      const uint8_t level = breathe(nowMs, applySpeed(6000, config.speed));
      return scaled(kViolet, scale8(brightness, scale8(level, 45)));
    }

    case Mode::Custom: {
      const Rgb custom{config.colorR, config.colorG, config.colorB};
      const uint8_t level = breathe(nowMs, applySpeed(2500, config.speed));
      return scaled(custom, scale8(brightness, level));
    }
  }
  return Rgb{};
}

}  // namespace arc
