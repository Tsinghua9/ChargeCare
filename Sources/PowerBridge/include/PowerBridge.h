#pragma once
#include <stdbool.h>
#include <stdint.h>

// Bits 0...4 correspond to 80, 85, 90, 95 and 100. No default when missing.
typedef struct {
    uint64_t mode;
    uint8_t limit;
    uint8_t choices;
    bool hasWriter;
    bool valid;
    // Preserve the independently reported level set, before the writer allowlist.
    uint64_t levelsLow;
    uint64_t levelsHigh;
} CareReading;

// Optional, display-only PowerUI state. Pass NULL for the write preflight.
CareReading CareRead(uint64_t *displayState);
// The sole mutation boundary. 100 is never a persistent setter argument.
// -1 = stopped before dispatch, 0 = outcome uncertain, 1 = accepted.
int CareChange(CareReading expected, bool temporary, uint8_t daily);
