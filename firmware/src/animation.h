// Animation engine: pure frame generation for every Arc Reactor mode.
// No Arduino or LED-library dependency, so the whole visual language is testable
// on the host (`pio test -e native`).
#pragma once

#include <cstdint>

#include "protocol.h"

namespace arc {

struct Rgb {
  uint8_t r = 0;
  uint8_t g = 0;
  uint8_t b = 0;
};

// Per-frame colour for one LED. Pure function of mode, LED index, and time —
// no global state, so tests can assert exact frames.
Rgb frameColor(Mode mode, uint16_t index, uint16_t ledCount, uint32_t nowMs,
               const Config& config);

// True when the mode produces no light at all (used to skip LED output entirely).
bool isBlankMode(Mode mode);

// How long a temporary mode should hold before reverting (§4).
uint32_t temporaryModeDurationMs(Mode mode);

// Priority-based arbitration between the active stable mode and a contender.
// Returns the mode that should actually be displayed.
Mode resolveMode(Mode current, Mode contender);

}  // namespace arc
