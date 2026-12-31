/* GEOS fastpath audio, the shared types.
 *
 * Only `audio_format_t` exists so far. Section 2.5 puts it in this file and F-114 takes
 * it by value, so the type has to be defined before the HDA block can compile -- the rest
 * of the header (the ring, the batch) belongs to F-124 and is written there. Declaring the
 * pieces in the order the sheet gives them would mean either a duplicated type or a unit
 * written before its user; the type itself is what is shared, so it comes first.
 *
 * Eight bytes, no pointer, copied by value across the driver boundary: nothing in it can
 * own memory, which is why a batch descriptor can carry it. */

#ifndef GEOS_FASTPATH_AUDIO_H
#define GEOS_FASTPATH_AUDIO_H

#include <stdint.h>

#include "kernel/port.h"

/* section 2.5: rate, then the two small counts, then two bytes of pad so that the
 * structure is eight and a `mov` can move it. */
typedef struct {
    uint32_t rate;
    uint8_t channels;
    uint8_t bits;
    uint8_t pad[2];
} audio_format_t;

GEOS_STATIC_ASSERT(sizeof(audio_format_t) == 8, "audio_format_t is 8 bytes");

/* the format v1 fixes (section 2.5, "48 kHz / 2 canaux / 16 bits en v1"). The field is
 * carried rather than assumed, so the two numbers a caller may not vary are named here
 * and not at each call site. */
#define AUDIO_RATE_V1     48000U
#define AUDIO_CHANNELS_V1 2U
#define AUDIO_BITS_V1     16U

#endif /* GEOS_FASTPATH_AUDIO_H */
