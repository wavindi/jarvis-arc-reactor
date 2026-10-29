#include "protocol.h"

namespace arc {
namespace {

inline void writeU16(uint8_t* p, uint16_t v) {
  p[0] = static_cast<uint8_t>(v & 0xFF);
  p[1] = static_cast<uint8_t>((v >> 8) & 0xFF);
}

inline uint16_t readU16(const uint8_t* p) {
  return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

}  // namespace

uint8_t modePriority(Mode mode) {
  switch (mode) {
    case Mode::Error: return 70;
    case Mode::Warning: return 60;
    case Mode::LowBattery: return 50;
    case Mode::Listening: return 40;
    case Mode::Speaking: return 35;
    case Mode::Thinking: return 30;
    case Mode::Notification: return 20;
    case Mode::Success: return 15;
    case Mode::Charging: return 10;
    case Mode::Custom: return 5;
    case Mode::Offline: return 4;
    case Mode::Standby: return 0;
  }
  return 0;
}

bool isTemporaryMode(Mode mode) {
  switch (mode) {
    case Mode::Notification:
    case Mode::Success:
    case Mode::Warning:
    case Mode::Error:
      return true;
    default:
      return false;
  }
}

Mode sanitizeBootMode(Mode mode) {
  // Booting straight into a transient state would leave the reactor stuck on a
  // flash animation with no way to clear it.
  return isTemporaryMode(mode) ? Mode::Standby : mode;
}

uint32_t estimateMilliamps(const Config& config) {
  // Worst case per WS2812B LED at full white, scaled by brightness (§3).
  const uint32_t leds = config.ledCount;
  const uint32_t brightness = config.brightness;
  return (leds * kMilliampsPerLedFullWhite * brightness) / 255u;
}

bool powerBudgetOk(const Config& config) {
  return estimateMilliamps(config) <= config.powerLimitMilliamps;
}

ParseResult parseFrame(const uint8_t* data, size_t length, Frame& out) {
  // A frame shorter than the header cannot be trusted, and has no sequence byte to
  // quote in a NAK — the caller drops it silently (docs/PROTOCOL.md §3).
  if (length < kHeaderSize) return ParseResult::TooShort;
  if (length > kMaxPacketSize) return ParseResult::TooLong;

  out.version = data[0];
  out.command = static_cast<Command>(data[1]);
  out.sequence = data[2];

  const size_t payloadLength = length - kHeaderSize;
  out.payloadLength = payloadLength;
  for (size_t i = 0; i < kPayloadSize; ++i) {
    out.payload[i] = i < payloadLength ? data[kHeaderSize + i] : 0;
  }
  return ParseResult::Ok;
}

StatusFrame buildStatus(const Config& config, uint8_t sequence, ErrorCode error) {
  StatusFrame frame;
  uint8_t* b = frame.buffer;
  b[0] = kProtocolVersion;
  b[1] = static_cast<uint8_t>(MessageType::Status);
  b[2] = sequence;
  b[3] = static_cast<uint8_t>(config.mode);
  b[4] = config.brightness;
  b[5] = config.speed;
  writeU16(b + 6, config.ledCount);
  writeU16(b + 8, static_cast<uint16_t>(estimateMilliamps(config)));
  b[10] = static_cast<uint8_t>(error);
  b[11] = kProtocolVersion;
  frame.length = 12;
  return frame;
}

StatusFrame buildAck(uint8_t sequence) {
  StatusFrame frame;
  frame.buffer[0] = kProtocolVersion;
  frame.buffer[1] = static_cast<uint8_t>(MessageType::Ack);
  frame.buffer[2] = sequence;
  frame.buffer[3] = 0;
  frame.length = 4;
  return frame;
}

StatusFrame buildNak(uint8_t sequence, ErrorCode error) {
  StatusFrame frame;
  frame.buffer[0] = kProtocolVersion;
  frame.buffer[1] = static_cast<uint8_t>(MessageType::Nak);
  frame.buffer[2] = sequence;
  frame.buffer[3] = static_cast<uint8_t>(error);
  frame.length = 4;
  return frame;
}

StatusFrame buildPong(uint8_t sequence, uint8_t tag) {
  StatusFrame frame;
  frame.buffer[0] = kProtocolVersion;
  frame.buffer[1] = static_cast<uint8_t>(MessageType::Pong);
  frame.buffer[2] = sequence;
  frame.buffer[3] = tag;
  frame.length = 4;
  return frame;
}

ApplyResult applyFrame(const Frame& frame, Config& config) {
  ApplyResult result;

  if (frame.version != kProtocolVersion) {
    result.reply = buildNak(frame.sequence, ErrorCode::BadVersion);
    return result;
  }

  switch (frame.command) {
    case Command::SetMode: {
      if (frame.payloadLength < 1) {
        result.reply = buildNak(frame.sequence, ErrorCode::BadPayload);
        return result;
      }
      const uint8_t raw = frame.payload[0];
      if (raw > static_cast<uint8_t>(Mode::Custom)) {
        result.reply = buildNak(frame.sequence, ErrorCode::BadPayload);
        return result;
      }
      config.mode = static_cast<Mode>(raw);
      result.configChanged = true;
      result.reply = buildAck(frame.sequence);
      return result;
    }

    case Command::SetColor: {
      if (frame.payloadLength < 3) {
        result.reply = buildNak(frame.sequence, ErrorCode::BadPayload);
        return result;
      }
      config.colorR = frame.payload[0];
      config.colorG = frame.payload[1];
      config.colorB = frame.payload[2];
      result.configChanged = true;
      result.reply = buildAck(frame.sequence);
      return result;
    }

    case Command::SetBrightness: {
      if (frame.payloadLength < 1) {
        result.reply = buildNak(frame.sequence, ErrorCode::BadPayload);
        return result;
      }
      const uint8_t level = frame.payload[0];
      if (level > config.hardBrightnessCap) {
        result.reply = buildNak(frame.sequence, ErrorCode::UnsafeBrightness);
        return result;
      }
      Config candidate = config;
      candidate.brightness = level;
      if (!powerBudgetOk(candidate)) {
        result.reply = buildNak(frame.sequence, ErrorCode::PowerLimit);
        return result;
      }
      config = candidate;
      result.configChanged = true;
      result.reply = buildAck(frame.sequence);
      return result;
    }

    case Command::SetSpeed: {
      if (frame.payloadLength < 1) {
        result.reply = buildNak(frame.sequence, ErrorCode::BadPayload);
        return result;
      }
      config.speed = frame.payload[0];
      result.configChanged = true;
      result.reply = buildAck(frame.sequence);
      return result;
    }

    case Command::SetLedCount: {
      if (frame.payloadLength < 2) {
        result.reply = buildNak(frame.sequence, ErrorCode::BadPayload);
        return result;
      }
      const uint16_t count = readU16(frame.payload);
      if (count == 0 || count > kMaxLeds) {
        result.reply = buildNak(frame.sequence, ErrorCode::LedCountRange);
        return result;
      }
      Config candidate = config;
      candidate.ledCount = count;
      if (!powerBudgetOk(candidate)) {
        result.reply = buildNak(frame.sequence, ErrorCode::PowerLimit);
        return result;
      }
      config = candidate;
      result.configChanged = true;
      result.reply = buildAck(frame.sequence);
      return result;
    }

    case Command::StopAnimation: {
      result.stopRequested = true;
      result.reply = buildAck(frame.sequence);
      return result;
    }

    case Command::GetStatus: {
      result.reply = buildStatus(config, frame.sequence, ErrorCode::None);
      return result;
    }

    case Command::SaveConfig: {
      result.persistRequested = true;
      result.reply = buildAck(frame.sequence);
      return result;
    }

    case Command::Ping: {
      const uint8_t tag = frame.payloadLength >= 1 ? frame.payload[0] : 0;
      result.reply = buildPong(frame.sequence, tag);
      return result;
    }

    case Command::Calibrate: {
      if (frame.payloadLength < 3) {
        result.reply = buildNak(frame.sequence, ErrorCode::BadPayload);
        return result;
      }
      const uint16_t total = readU16(frame.payload + 1);
      if (total == 0 || total > kMaxLeds) {
        result.reply = buildNak(frame.sequence, ErrorCode::LedCountRange);
        return result;
      }
      Config candidate = config;
      candidate.ledCount = total;
      if (!powerBudgetOk(candidate)) {
        result.reply = buildNak(frame.sequence, ErrorCode::PowerLimit);
        return result;
      }
      config = candidate;
      result.configChanged = true;
      result.reply = buildAck(frame.sequence);
      return result;
    }

    case Command::SetPowerLimit: {
      if (frame.payloadLength < 2) {
        result.reply = buildNak(frame.sequence, ErrorCode::BadPayload);
        return result;
      }
      const uint16_t limit = readU16(frame.payload);
      if (limit == 0) {
        result.reply = buildNak(frame.sequence, ErrorCode::BadPayload);
        return result;
      }
      config.powerLimitMilliamps = limit;
      // Lowering the budget may invalidate the current brightness: clamp rather than NAK,
      // because the operator is explicitly tightening a safety limit.
      while (config.brightness > 0 && !powerBudgetOk(config)) {
        --config.brightness;
      }
      result.configChanged = true;
      result.reply = buildAck(frame.sequence);
      return result;
    }

    case Command::ResetConfig: {
      const uint8_t cap = config.hardBrightnessCap;
      const uint16_t limit = config.powerLimitMilliamps;
      config = Config{};
      config.hardBrightnessCap = cap;
      config.powerLimitMilliamps = limit;
      result.configChanged = true;
      result.resetRequested = true;
      result.reply = buildAck(frame.sequence);
      return result;
    }
  }

  result.reply = buildNak(frame.sequence, ErrorCode::BadCommand);
  return result;
}

}  // namespace arc
