/* GEOS universal status codes, ABI layer.
 * F-006 needs the return type of kernel_main, the whole table is fixed by the
 * reference sheet so it is written once here and never redefined elsewhere. */

#ifndef GEOS_ABI_STATUS_H
#define GEOS_ABI_STATUS_H

#include <stdint.h>

/* returned by everything that can fail, the produced value travels in out_* */
typedef int32_t geos_status_t;

/* A boolean that crosses the kernel boundary, sheet section 2.1: one byte, with two
 * names, never _Bool, because _Bool has no size the ABI fixes and a syscall argument
 * is not a place to find out. */
typedef uint8_t geo_bool_t;
#define GEO_FALSE 0U
#define GEO_TRUE  1U

#define GEO_OK          0
#define GEO_E_INVAL    (-1)  /* invalid argument */
#define GEO_E_NOMEM    (-2)  /* out of memory */
#define GEO_E_FAULT    (-3)  /* bad user pointer */
#define GEO_E_IO       (-4)
#define GEO_E_TIMEOUT  (-5)
#define GEO_E_ABI      (-6)  /* incompatible binary */
#define GEO_E_BUSY     (-7)
#define GEO_E_PERM     (-8)
#define GEO_E_NODEV    (-9)
#define GEO_E_NOSYS   (-10)  /* unknown syscall */

#endif /* GEOS_ABI_STATUS_H */