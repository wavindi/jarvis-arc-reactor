// Arc Reactor BLE protocol — wire format, validation, and command dispatch.
// Mirrors docs/PROTOCOL.md. All parsing is pure (no Arduino dependencies) so it
// is unit-testable on the host with `pio test -e native`.
#pragma once

#include <cstddef>
#include <cstdint>

namespace arc {

// ---- Constants (docs/PROTOCOL.md §1) -------------------------------------
constexpr uint8_t kProtocolVersion = 1;
constexpr size_t kMaxPacketSize = 20;
// 3-byte header: version, command, sequence (docs/PROTOCOL.md §2).
constexpr size_t kHeaderSize = 3;
constexpr size_t kPayloadSize = kMaxPacketSize - kHeaderSize;
constexpr uint16_t kMaxLeds = 256;
constexpr uint8_t kMaxBrightness = 255;
// Conservative bench-verified defaults; raise only after hardware verification.
constexpr uint8_t kDefaultBrightness = 128;
constexpr uint8_t kDefaultSpeed = 128;
constexpr uint8_t kDefaultHardBrightnessCap = 200;
constexpr uint16_t kDefaultLedCount = 24;
constexpr uint16_t kDefaultPowerLimitMilliamps = 1500;
constexpr uint8_t kMilliampsPerLedFullWhite = 60;

// ---- Command IDs ---------------------------------------------------------
enum class Command : uint8_t {
  SetMode = 0x01,
  SetColor = 0x02,
  SetBrightness = 0x03,
  SetSpeed = 0x04,
  SetLedCount = 0x05,
  StopAnimation = 0x06,
  GetStatus = 0x07,
  SaveConfig = 0x08,
  Ping = 0x09,
  Calibrate = 0x0A,
  SetPowerLimit = 0x0B,
  ResetConfig = 0x0C,
};

// ---- Message types (peripheral → central) --------------------------------
enum class MessageType : uint8_t {
  Status = 0x80,
  Ack = 0x81,
  Nak = 0x82,
  Pong = 0x83,
};

// ---- Error codes ---------------------------------------------------------
enum class ErrorCode : uint8_t {
  None = 0x00,
  BadVersion = 0x01,
  BadCommand = 0x02,
  BadPayload = 0x03,
  PayloadTooLong = 0x04,
  UnsafeBrightness = 0x05,
  LedCountRange = 0x06,
  PowerLimit = 0x07,
  NotSaved = 0x08,
};

// ---- Animation modes (§4) ------------------------------------------------
enum class Mode : uint8_t {
  Standby = 0x00,
  Listening = 0x01,
  Thinking = 0x02,
  Speaking = 0x03,
  Notification = 0x04,
  Success = 0x05,
  Warning = 0x06,
  Error = 0x07,
  Charging = 0x08,
  LowBattery = 0x09,
  Offline = 0x0A,
  Custom = 0x0B,
};

// Priority table (§4). Higher wins.
uint8_t modePriority(Mode mode);
// Temporary states hold for a bounded time then revert to the previous stable state.
bool isTemporaryMode(Mode mode);
// Never restored from NVS: the reactor must not boot into a transient state.
Mode sanitizeBootMode(Mode mode);

// ---- Device configuration ------------------------------------------------
struct Config {
  Mode mode = Mode::Standby;
  uint8_t brightness = kDefaultBrightness;
  uint8_t speed = kDefaultSpeed;
  uint16_t ledCount = kDefaultLedCount;
  uint16_t powerLimitMilliamps = kDefaultPowerLimitMilliamps;
  uint8_t hardBrightnessCap = kDefaultHardBrightnessCap;
  uint8_t colorR = 0;
  uint8_t colorG = 180;
  uint8_t colorB = 255;
};

// Worst-case draw for the current configuration (§3).
uint32_t estimateMilliamps(const Config& config);
// True when `config` stays inside its own power budget and brightness cap.
bool powerBudgetOk(const Config& config);

// ---- Inbound frame -------------------------------------------------------
struct Frame {
  uint8_t version = 0;
  Command command = Command::Ping;
  uint8_t sequence = 0;
  uint8_t payload[kPayloadSize] = {0};
  size_t payloadLength = 0;
};

enum class ParseResult {
  Ok,
  TooShort,   // fewer than kHeaderSize bytes: dropped, no reply possible
  TooLong,    // exceeded kMaxPacketSize
};

// Parses a CONTROL write. Validation of version/command/payload values is the
// dispatcher's job so it can answer with a precise NAK.
ParseResult parseFrame(const uint8_t* data, size_t length, Frame& out);

// ---- Outbound frames -----------------------------------------------------
struct StatusFrame {
  uint8_t buffer[12] = {0};
  size_t length = 0;
};

StatusFrame buildStatus(const Config& config, uint8_t sequence, ErrorCode error);

// ACK / NAK / PONG share a compact 4-byte shape.
StatusFrame buildAck(uint8_t sequence);
StatusFrame buildNak(uint8_t sequence, ErrorCode error);
StatusFrame buildPong(uint8_t sequence, uint8_t tag);

// ---- Command dispatch ----------------------------------------------------
// Result of applying one frame: what to reply, and whether config was mutated.
struct ApplyResult {
  StatusFrame reply{};
  bool hasReply = true;
  bool configChanged = false;
  bool persistRequested = false;
  bool resetRequested = false;
  bool stopRequested = false;
};

// Applies `frame` to `config` with full validation. Mutates `config` only when the
// command is valid and inside all safety limits — a rejected command never leaves a
// half-applied state (§3).
ApplyResult applyFrame(const Frame& frame, Config& config);

}  // namespace arc
