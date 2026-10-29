// Host-side unit tests for the BLE protocol codec, validation and power model.
// Run: ~/tools/pio-venv/bin/pio test -e native
#include <unity.h>

#include <cstring>

#include "protocol.h"

using namespace arc;

namespace {

Frame makeFrame(Command command, uint8_t sequence, const uint8_t* payload, size_t length) {
  Frame frame;
  frame.version = kProtocolVersion;
  frame.command = command;
  frame.sequence = sequence;
  frame.payloadLength = length;
  for (size_t i = 0; i < kPayloadSize; ++i) {
    frame.payload[i] = i < length ? payload[i] : 0;
  }
  return frame;
}

}  // namespace

void test_parse_rejects_short_frame() {
  const uint8_t data[2] = {kProtocolVersion, 0x07};
  Frame frame;
  TEST_ASSERT_EQUAL(static_cast<int>(ParseResult::TooShort),
                    static_cast<int>(parseFrame(data, 2, frame)));
}

void test_parse_rejects_oversized_frame() {
  uint8_t data[kMaxPacketSize + 1] = {0};
  data[0] = kProtocolVersion;
  Frame frame;
  TEST_ASSERT_EQUAL(static_cast<int>(ParseResult::TooLong),
                    static_cast<int>(parseFrame(data, kMaxPacketSize + 1, frame)));
}

void test_parse_header_only_frame() {
  // 3-byte header with no payload.
  const uint8_t data[3] = {kProtocolVersion, static_cast<uint8_t>(Command::GetStatus), 0x2A};
  Frame frame;
  TEST_ASSERT_EQUAL(static_cast<int>(ParseResult::Ok),
                    static_cast<int>(parseFrame(data, 3, frame)));
  TEST_ASSERT_EQUAL(0x2A, frame.sequence);
  TEST_ASSERT_EQUAL(static_cast<int>(Command::GetStatus), static_cast<int>(frame.command));
  TEST_ASSERT_EQUAL(0, frame.payloadLength);
}

void test_parse_copies_payload_and_zero_pads() {
  // version, command, sequence, then r/g/b.
  const uint8_t data[6] = {kProtocolVersion, static_cast<uint8_t>(Command::SetColor), 0x05,
                           10, 20, 30};
  Frame frame;
  parseFrame(data, 6, frame);
  TEST_ASSERT_EQUAL(3, frame.payloadLength);
  TEST_ASSERT_EQUAL(10, frame.payload[0]);
  TEST_ASSERT_EQUAL(20, frame.payload[1]);
  TEST_ASSERT_EQUAL(30, frame.payload[2]);
  TEST_ASSERT_EQUAL(0, frame.payload[3]);
}

void test_bad_protocol_version_is_naked() {
  Config config;
  Frame frame = makeFrame(Command::Ping, 7, nullptr, 0);
  frame.version = 99;
  const ApplyResult result = applyFrame(frame, config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(MessageType::Nak), result.reply.buffer[1]);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(ErrorCode::BadVersion), result.reply.buffer[3]);
}

void test_unknown_command_is_naked() {
  Config config;
  Frame frame = makeFrame(static_cast<Command>(0x7F), 3, nullptr, 0);
  const ApplyResult result = applyFrame(frame, config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(MessageType::Nak), result.reply.buffer[1]);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(ErrorCode::BadCommand), result.reply.buffer[3]);
}

void test_set_mode_applies_and_acks() {
  Config config;
  const uint8_t payload[1] = {static_cast<uint8_t>(Mode::Thinking)};
  const ApplyResult result = applyFrame(makeFrame(Command::SetMode, 9, payload, 1), config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(MessageType::Ack), result.reply.buffer[1]);
  TEST_ASSERT_EQUAL(9, result.reply.buffer[2]);
  TEST_ASSERT_TRUE(result.configChanged);
  TEST_ASSERT_EQUAL(static_cast<int>(Mode::Thinking), static_cast<int>(config.mode));
}

void test_set_mode_rejects_unknown_mode() {
  Config config;
  const uint8_t before = static_cast<uint8_t>(config.mode);
  const uint8_t payload[1] = {0x55};
  const ApplyResult result = applyFrame(makeFrame(Command::SetMode, 1, payload, 1), config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(MessageType::Nak), result.reply.buffer[1]);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(ErrorCode::BadPayload), result.reply.buffer[3]);
  TEST_ASSERT_EQUAL(before, static_cast<uint8_t>(config.mode));
}

void test_brightness_above_hard_cap_is_rejected() {
  Config config;
  const uint8_t payload[1] = {static_cast<uint8_t>(config.hardBrightnessCap + 1)};
  const ApplyResult result =
      applyFrame(makeFrame(Command::SetBrightness, 2, payload, 1), config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(ErrorCode::UnsafeBrightness), result.reply.buffer[3]);
  TEST_ASSERT_EQUAL(kDefaultBrightness, config.brightness);
}

void test_brightness_within_cap_applies() {
  Config config;
  const uint8_t payload[1] = {40};
  const ApplyResult result =
      applyFrame(makeFrame(Command::SetBrightness, 2, payload, 1), config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(MessageType::Ack), result.reply.buffer[1]);
  TEST_ASSERT_EQUAL(40, config.brightness);
}

void test_led_count_zero_rejected() {
  Config config;
  const uint8_t payload[2] = {0, 0};
  const ApplyResult result =
      applyFrame(makeFrame(Command::SetLedCount, 4, payload, 2), config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(ErrorCode::LedCountRange), result.reply.buffer[3]);
  TEST_ASSERT_EQUAL(kDefaultLedCount, config.ledCount);
}

void test_led_count_above_max_rejected() {
  Config config;
  const uint16_t bad = kMaxLeds + 1;
  const uint8_t payload[2] = {static_cast<uint8_t>(bad & 0xFF),
                              static_cast<uint8_t>(bad >> 8)};
  const ApplyResult result =
      applyFrame(makeFrame(Command::SetLedCount, 5, payload, 2), config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(ErrorCode::LedCountRange), result.reply.buffer[3]);
}

void test_led_count_valid_applies_little_endian() {
  Config config;
  const uint16_t count = 40;
  const uint8_t payload[2] = {static_cast<uint8_t>(count & 0xFF),
                              static_cast<uint8_t>(count >> 8)};
  const ApplyResult result =
      applyFrame(makeFrame(Command::SetLedCount, 6, payload, 2), config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(MessageType::Ack), result.reply.buffer[1]);
  TEST_ASSERT_EQUAL(count, config.ledCount);
}

void test_led_count_tripping_power_budget_is_rejected() {
  Config config;
  config.brightness = 200;   // at the hard cap
  config.ledCount = 24;
  // 200 brightness x 60 mA per LED: 24 LEDs is inside 1500 mA, 255 is not.
  const uint16_t oversized = 255;
  const uint8_t payload[2] = {static_cast<uint8_t>(oversized & 0xFF),
                              static_cast<uint8_t>(oversized >> 8)};
  const ApplyResult result =
      applyFrame(makeFrame(Command::SetLedCount, 7, payload, 2), config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(ErrorCode::PowerLimit), result.reply.buffer[3]);
  TEST_ASSERT_EQUAL(24, config.ledCount);
}

void test_ping_returns_pong_echoing_tag() {
  Config config;
  const uint8_t payload[1] = {0x5C};
  const ApplyResult result = applyFrame(makeFrame(Command::Ping, 11, payload, 1), config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(MessageType::Pong), result.reply.buffer[1]);
  TEST_ASSERT_EQUAL(11, result.reply.buffer[2]);
  TEST_ASSERT_EQUAL(0x5C, result.reply.buffer[3]);
}

void test_get_status_returns_full_status_block() {
  Config config;
  config.mode = Mode::Listening;
  config.brightness = 100;
  config.speed = 90;
  config.ledCount = 30;
  const ApplyResult result = applyFrame(makeFrame(Command::GetStatus, 12, nullptr, 0), config);
  TEST_ASSERT_EQUAL(12, result.reply.length);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(MessageType::Status), result.reply.buffer[1]);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(Mode::Listening), result.reply.buffer[3]);
  TEST_ASSERT_EQUAL(100, result.reply.buffer[4]);
  TEST_ASSERT_EQUAL(90, result.reply.buffer[5]);
  TEST_ASSERT_EQUAL(30, result.reply.buffer[6]);
  TEST_ASSERT_EQUAL(0, result.reply.buffer[7]);
  TEST_ASSERT_EQUAL(kProtocolVersion, result.reply.buffer[11]);
}

void test_save_and_reset_flags() {
  Config config;
  const ApplyResult save = applyFrame(makeFrame(Command::SaveConfig, 13, nullptr, 0), config);
  TEST_ASSERT_TRUE(save.persistRequested);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(MessageType::Ack), save.reply.buffer[1]);

  config.mode = Mode::Custom;
  config.brightness = 30;
  const ApplyResult reset = applyFrame(makeFrame(Command::ResetConfig, 14, nullptr, 0), config);
  TEST_ASSERT_TRUE(reset.resetRequested);
  TEST_ASSERT_EQUAL(static_cast<int>(Mode::Standby), static_cast<int>(config.mode));
  TEST_ASSERT_EQUAL(kDefaultBrightness, config.brightness);
  TEST_ASSERT_EQUAL(kDefaultLedCount, config.ledCount);
}

void test_stop_animation_flag_only() {
  Config config;
  const uint8_t modePayload[1] = {static_cast<uint8_t>(Mode::Speaking)};
  applyFrame(makeFrame(Command::SetMode, 15, modePayload, 1), config);
  const ApplyResult result = applyFrame(makeFrame(Command::StopAnimation, 16, nullptr, 0), config);
  TEST_ASSERT_TRUE(result.stopRequested);
  TEST_ASSERT_FALSE(result.configChanged);
  TEST_ASSERT_EQUAL(static_cast<int>(Mode::Speaking), static_cast<int>(config.mode));
}

void test_set_power_limit_clamps_brightness() {
  Config config;
  config.brightness = 200;
  config.ledCount = 40;  // 40 x 60 x 200/255 = 1882 mA > 1500 default? clamped below
  const uint16_t limit = 500;
  const uint8_t payload[2] = {static_cast<uint8_t>(limit & 0xFF),
                              static_cast<uint8_t>(limit >> 8)};
  const ApplyResult result =
      applyFrame(makeFrame(Command::SetPowerLimit, 17, payload, 2), config);
  TEST_ASSERT_EQUAL(static_cast<uint8_t>(MessageType::Ack), result.reply.buffer[1]);
  TEST_ASSERT_EQUAL(limit, config.powerLimitMilliamps);
  TEST_ASSERT_TRUE(estimateMilliamps(config) <= limit);
}

void test_power_estimation_formula() {
  Config config;
  config.ledCount = 50;
  config.brightness = 255;
  // 50 * 60 * 255 / 255 = 3000 mA
  TEST_ASSERT_EQUAL(3000, static_cast<int>(estimateMilliamps(config)));
  config.brightness = 0;
  TEST_ASSERT_EQUAL(0, static_cast<int>(estimateMilliamps(config)));
}

void test_boot_mode_never_temporary() {
  TEST_ASSERT_EQUAL(static_cast<int>(Mode::Standby),
                    static_cast<int>(sanitizeBootMode(Mode::Notification)));
  TEST_ASSERT_EQUAL(static_cast<int>(Mode::Standby),
                    static_cast<int>(sanitizeBootMode(Mode::Error)));
  TEST_ASSERT_EQUAL(static_cast<int>(Mode::Listening),
                    static_cast<int>(sanitizeBootMode(Mode::Listening)));
}

void test_priority_ordering() {
  TEST_ASSERT_TRUE(modePriority(Mode::Error) > modePriority(Mode::Warning));
  TEST_ASSERT_TRUE(modePriority(Mode::Warning) > modePriority(Mode::LowBattery));
  TEST_ASSERT_TRUE(modePriority(Mode::Listening) > modePriority(Mode::Thinking));
  TEST_ASSERT_TRUE(modePriority(Mode::Notification) > modePriority(Mode::Standby));
  TEST_ASSERT_TRUE(modePriority(Mode::Offline) > modePriority(Mode::Standby));
}

int main(int, char**) {
  UNITY_BEGIN();
  RUN_TEST(test_parse_rejects_short_frame);
  RUN_TEST(test_parse_rejects_oversized_frame);
  RUN_TEST(test_parse_header_only_frame);
  RUN_TEST(test_parse_copies_payload_and_zero_pads);
  RUN_TEST(test_bad_protocol_version_is_naked);
  RUN_TEST(test_unknown_command_is_naked);
  RUN_TEST(test_set_mode_applies_and_acks);
  RUN_TEST(test_set_mode_rejects_unknown_mode);
  RUN_TEST(test_brightness_above_hard_cap_is_rejected);
  RUN_TEST(test_brightness_within_cap_applies);
  RUN_TEST(test_led_count_zero_rejected);
  RUN_TEST(test_led_count_above_max_rejected);
  RUN_TEST(test_led_count_valid_applies_little_endian);
  RUN_TEST(test_led_count_tripping_power_budget_is_rejected);
  RUN_TEST(test_ping_returns_pong_echoing_tag);
  RUN_TEST(test_get_status_returns_full_status_block);
  RUN_TEST(test_save_and_reset_flags);
  RUN_TEST(test_stop_animation_flag_only);
  RUN_TEST(test_set_power_limit_clamps_brightness);
  RUN_TEST(test_power_estimation_formula);
  RUN_TEST(test_boot_mode_never_temporary);
  RUN_TEST(test_priority_ordering);
  return UNITY_END();
}
