// Arc Reactor firmware — Seeed Studio XIAO ESP32-C3 + WS2812B.
// BLE peripheral implementing docs/PROTOCOL.md; animations generated locally.
#include <Adafruit_NeoPixel.h>
#include <Arduino.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <Preferences.h>

#include "animation.h"
#include "protocol.h"

// ---- Pin / build configuration -------------------------------------------
// Verified for the XIAO ESP32-C3. Do not change the data pin without checking
// docs/HARDWARE.md: WS2812B needs a 5V-tolerant level shifter off a 3.3V GPIO.
#ifndef ARC_LED_PIN
#define ARC_LED_PIN D8  // GPIO8 on the XIAO ESP32-C3 header
#endif
// Optional physical button. -1 disables the feature entirely so an unverified
// board never reads a floating pin.
#ifndef ARC_BUTTON_PIN
#define ARC_BUTTON_PIN -1
#endif
// Hard ceiling on the pixels the firmware will ever drive, regardless of config.
#ifndef ARC_PIXEL_BUFFER
#define ARC_PIXEL_BUFFER arc::kMaxLeds
#endif

namespace {

constexpr char kDeviceName[] = "JARVIS-ArcReactor";
constexpr char kServiceUuid[] = "a5c10001-4a1f-4b8e-9c3d-1e2f3a4b5c60";
constexpr char kControlUuid[] = "a5c10002-4a1f-4b8e-9c3d-1e2f3a4b5c60";
constexpr char kStatusUuid[] = "a5c10003-4a1f-4b8e-9c3d-1e2f3a4b5c60";
constexpr char kConfigUuid[] = "a5c10004-4a1f-4b8e-9c3d-1e2f3a4b5c60";

// Once the central disconnects, hold the last state briefly then fall back to OFFLINE
// (docs/PROTOCOL.md §4).
constexpr uint32_t kDisconnectGraceMs = 30000;
constexpr uint32_t kFrameIntervalMs = 33;  // ~30 fps

Adafruit_NeoPixel* gStrip = nullptr;
Preferences gPrefs;
arc::Config gConfig;
BLECharacteristic* gStatusChar = nullptr;

bool gCentralConnected = false;
uint32_t gDisconnectedAtMs = 0;
bool gOfflineLatched = false;
bool gStopped = false;

// Temporary-mode bookkeeping: when a NOTIFICATION/SUCCESS/ERROR ends, revert to the
// previously active stable state (§4).
arc::Mode gStableMode = arc::Mode::Standby;
arc::Mode gTemporaryMode = arc::Mode::Standby;
uint32_t gTemporaryUntilMs = 0;
bool gTemporaryActive = false;

uint32_t nowMs() { return millis(); }

arc::Mode effectiveMode(uint32_t now) {
  if (gTemporaryActive) {
    if (now >= gTemporaryUntilMs) {
      gTemporaryActive = false;
      return gStableMode;
    }
    return gTemporaryMode;
  }
  return gStableMode;
}

void persistConfig() {
  gPrefs.putUChar("mode", static_cast<uint8_t>(arc::sanitizeBootMode(gConfig.mode)));
  gPrefs.putUChar("bright", gConfig.brightness);
  gPrefs.putUChar("speed", gConfig.speed);
  gPrefs.putUShort("leds", gConfig.ledCount);
  gPrefs.putUShort("power", gConfig.powerLimitMilliamps);
  gPrefs.putUChar("r", gConfig.colorR);
  gPrefs.putUChar("g", gConfig.colorG);
  gPrefs.putUChar("b", gConfig.colorB);
}

void loadConfig() {
  gConfig.mode = arc::sanitizeBootMode(
      static_cast<arc::Mode>(gPrefs.getUChar("mode", static_cast<uint8_t>(arc::Mode::Standby))));
  gConfig.brightness = gPrefs.getUChar("bright", arc::kDefaultBrightness);
  gConfig.speed = gPrefs.getUChar("speed", arc::kDefaultSpeed);
  gConfig.ledCount = gPrefs.getUShort("leds", arc::kDefaultLedCount);
  gConfig.powerLimitMilliamps =
      gPrefs.getUShort("power", arc::kDefaultPowerLimitMilliamps);
  gConfig.colorR = gPrefs.getUChar("r", 0);
  gConfig.colorG = gPrefs.getUChar("g", 180);
  gConfig.colorB = gPrefs.getUChar("b", 255);

  // Clamp anything the safety model no longer allows (e.g. after a firmware update
  // that tightened the caps).
  if (gConfig.ledCount == 0 || gConfig.ledCount > arc::kMaxLeds) {
    gConfig.ledCount = arc::kDefaultLedCount;
  }
  if (gConfig.brightness > gConfig.hardBrightnessCap) {
    gConfig.brightness = gConfig.hardBrightnessCap;
  }
  while (gConfig.brightness > 0 && !arc::powerBudgetOk(gConfig)) {
    --gConfig.brightness;
  }
  gStableMode = gConfig.mode;
}

void applyModeFromConfig() {
  const arc::Mode requested = gConfig.mode;
  if (arc::isTemporaryMode(requested)) {
    gTemporaryMode = requested;
    gTemporaryActive = true;
    gTemporaryUntilMs = nowMs() + arc::temporaryModeDurationMs(requested);
  } else {
    gStableMode = arc::resolveMode(gStableMode, requested);
    if (arc::modePriority(requested) >= arc::modePriority(gStableMode)) {
      gStableMode = requested;
    }
    gTemporaryActive = false;
  }
}

void notifyStatus(uint8_t sequence, arc::ErrorCode error) {
  if (gStatusChar == nullptr) return;
  const arc::StatusFrame status = arc::buildStatus(gConfig, sequence, error);
  gStatusChar->setValue(const_cast<uint8_t*>(status.buffer), status.length);
  gStatusChar->notify();
}

void sendRaw(const arc::StatusFrame& frame) {
  if (gStatusChar == nullptr) return;
  gStatusChar->setValue(const_cast<uint8_t*>(frame.buffer), frame.length);
  gStatusChar->notify();
}

class ControlCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic* characteristic) override {
    // ESP32 BLE core returns Arduino String here, not std::string.
    const String value = characteristic->getValue();
    const auto* data = reinterpret_cast<const uint8_t*>(value.c_str());
    const size_t length = value.length();

    arc::Frame frame;
    const arc::ParseResult parsed = arc::parseFrame(data, length, frame);
    if (parsed == arc::ParseResult::TooShort) return;  // cannot trust the sequence byte
    if (parsed == arc::ParseResult::TooLong) {
      const uint8_t seq = length >= 3 ? data[2] : 0;
      sendRaw(arc::buildNak(seq, arc::ErrorCode::PayloadTooLong));
      return;
    }

    const arc::ApplyResult result = arc::applyFrame(frame, gConfig);
    if (result.hasReply) sendRaw(result.reply);

    if (result.configChanged) applyModeFromConfig();
    if (result.stopRequested) gStopped = true;
    if (result.persistRequested) {
      persistConfig();
    }
    if (result.resetRequested) {
      persistConfig();
      gStableMode = gConfig.mode;
      gTemporaryActive = false;
      gStopped = false;
    }

    // Applying a durable new mode releases a previous STOP freeze.
    if (result.configChanged) gStopped = false;

    if (result.configChanged || result.resetRequested) {
      notifyStatus(frame.sequence, arc::ErrorCode::None);
    }
  }
};

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer* server) override {
    gCentralConnected = true;
    gOfflineLatched = false;
    gDisconnectedAtMs = 0;
    // Unsolicited status so the app can render immediately (§2).
    notifyStatus(0, arc::ErrorCode::None);
  }

  void onDisconnect(BLEServer* server) override {
    gCentralConnected = false;
    gDisconnectedAtMs = nowMs();
    // Keep advertising so a reconnect does not need a reboot.
    server->startAdvertising();
  }
};

arc::Mode modeFromButtonPress() {
  // Cycle through the modes a wearer can reach without the phone (§1 "optional button").
  // Unused when ARC_BUTTON_PIN is disabled; kept for builds that enable the button.
  [[maybe_unused]] const arc::Mode cycle[] = {arc::Mode::Standby, arc::Mode::Listening,
                                              arc::Mode::Thinking, arc::Mode::Speaking,
                                              arc::Mode::Offline};
  constexpr size_t count = sizeof(cycle) / sizeof(cycle[0]);
  for (size_t i = 0; i < count; ++i) {
    if (cycle[i] == gStableMode) return cycle[(i + 1) % count];
  }
  return arc::Mode::Standby;
}

void pollButton() {
#if ARC_BUTTON_PIN >= 0
  static bool lastPressed = false;
  static uint32_t lastChangeMs = 0;
  const bool pressed = digitalRead(ARC_BUTTON_PIN) == LOW;
  const uint32_t now = nowMs();
  if (pressed != lastPressed && now - lastChangeMs > 40) {  // debounce
    lastChangeMs = now;
    lastPressed = pressed;
    if (pressed) {
      gStableMode = modeFromButtonPress();
      gTemporaryActive = false;
      notifyStatus(0, arc::ErrorCode::None);
    }
  }
#endif
}

void renderFrame(uint32_t now) {
  if (gStrip == nullptr) return;

  // Disconnect grace: fall back to OFFLINE instead of freezing (§4).
  if (!gCentralConnected && !gOfflineLatched) {
    if (gDisconnectedAtMs != 0 && now - gDisconnectedAtMs >= kDisconnectGraceMs) {
      gOfflineLatched = true;
      gStableMode = arc::Mode::Offline;
      gTemporaryActive = false;
    }
  }

  const arc::Mode mode = effectiveMode(now);
  const uint16_t leds = gConfig.ledCount;

  if (gStopped) {
    gStrip->show();
    return;
  }

  for (uint16_t i = 0; i < leds; ++i) {
    const arc::Rgb c = arc::frameColor(mode, i, leds, now, gConfig);
    gStrip->setPixelColor(i, gStrip->Color(c.r, c.g, c.b));
  }
  gStrip->show();
}

}  // namespace

void setup() {
  Serial.begin(115200);

  gPrefs.begin("arc", false);
  loadConfig();

  gStrip = new Adafruit_NeoPixel(gConfig.ledCount, ARC_LED_PIN, NEO_GRB + NEO_KHZ800);
  gStrip->begin();
  gStrip->clear();
  gStrip->show();

#if ARC_BUTTON_PIN >= 0
  pinMode(ARC_BUTTON_PIN, INPUT_PULLUP);
#endif

  BLEDevice::init(kDeviceName);
  BLEServer* server = BLEDevice::createServer();
  server->setCallbacks(new ServerCallbacks());

  BLEService* service = server->createService(kServiceUuid);

  BLECharacteristic* control = service->createCharacteristic(
      kControlUuid, BLECharacteristic::PROPERTY_WRITE);
  control->setCallbacks(new ControlCallbacks());

  gStatusChar = service->createCharacteristic(
      kStatusUuid, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
  // Notifications are enabled by the central writing the CCCD; newer ESP32 BLE cores no
  // longer ship the BLE2902 helper class, so the descriptor is created explicitly.
  gStatusChar->addDescriptor(new BLEDescriptor(BLEUUID(static_cast<uint16_t>(0x2902))));
  const arc::StatusFrame initial = arc::buildStatus(gConfig, 0, arc::ErrorCode::None);
  gStatusChar->setValue(const_cast<uint8_t*>(initial.buffer), initial.length);

  BLECharacteristic* configuration = service->createCharacteristic(
      kConfigUuid, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_WRITE);
  uint8_t configBytes[4] = {static_cast<uint8_t>(gConfig.mode), gConfig.brightness,
                            gConfig.speed, 0};
  configuration->setValue(configBytes, sizeof(configBytes));

  service->start();

  BLEAdvertising* advertising = BLEDevice::getAdvertising();
  advertising->addServiceUUID(kServiceUuid);
  advertising->setScanResponse(true);
  advertising->setMinPreferred(0x06);
  BLEDevice::startAdvertising();

  Serial.printf("[arc] ready: mode=%u leds=%u bright=%u\n",
                static_cast<unsigned>(gConfig.mode), gConfig.ledCount, gConfig.brightness);
}

void loop() {
  static uint32_t lastFrameMs = 0;
  const uint32_t now = nowMs();

  pollButton();

  if (now - lastFrameMs >= kFrameIntervalMs) {
    lastFrameMs = now;
    renderFrame(now);
  }

  delay(1);
}
