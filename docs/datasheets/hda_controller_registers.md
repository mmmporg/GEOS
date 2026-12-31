# HDA controller: the register map F-110 … F-117 already assume

Source: **Intel High Definition Audio Specification, Revision 1.0a**, §3.3 (memory mapped
registers), §3.6.5, §4.4, §4.5. Fetched 2026-12-31. MMIO base = BAR0 of the PCI function
(class 04, subclass 03), which F-118's sibling already maps `UC`.

## Global and controller registers

| Offset | End | Symbol | What it is |
| :--- | :--- | :--- | :--- |
| 0x00 | 0x01 | GCAP | global capabilities: output streams (15:12), input streams (11:8), 64OK (0) |
| 0x02 | 0x02 | VMIN | minor version |
| 0x03 | 0x03 | VMAJ | major version |
| 0x08 | 0x0B | GCTL | global control, `CRST` = bit 0 |
| 0x0E | 0x0F | STATESTS | codec state change: bit *n* set means SDI*n* holds a codec that has been detected |
| 0x1A | 0x1B | INSTRMPAY | input stream payload capability |
| 0x20 | 0x23 | INTCTL | global interrupt enable, per stream bits |
| 0x24 | 0x27 | INTSTS | global interrupt status |
| 0x30 | 0x33 | WALCLK | wall clock counter, 44.1 kHz frame counter |
| 0x38 | 0x3B | SSYNC | stream synchronisation bits, one per stream descriptor |
| 0x40 | 0x43 | CORBLBASE | CORB lower base, 128-byte aligned (bits 31:7 RW, 6:0 hardwired 0) |
| 0x44 | 0x47 | CORBUBASE | CORB upper base, 0 when `GCAP.64OK` = 0 |
| 0x48 | 0x49 | CORBWP | CORB write pointer, **8 bits**: software writes the last valid entry's index |
| 0x4A | 0x4B | CORBRP | CORB read pointer, bit 15 = reset the pointer |
| 0x4C | 0x4D | CORBCTL | bit 1 `CORBDMAEN`, bit 0 `CORBRUN` |
| 0x4E | 0x4E | CORBSIZE | bits 1:0 choose 2 / 16 / 256 entries; bits 7:4 capability mask |
| 0x50 | 0x53 | RIRBLBASE | RIRB lower base, 128-byte aligned |
| 0x54 | 0x57 | RIRBUBASE | RIRB upper base |
| 0x58 | 0x59 | RIRBWP | RIRB write pointer, **bit 15** = write 1 to reset it, bits 7:0 = last valid entry |
| 0x5A | 0x5B | RINTCNT | responses per interrupt |
| 0x5C | 0x5C | RIRBCTL | bit 2 `RIRBOIC`, bit 1 `RIRBDMAEN`, bit 0 `RINTCTL` |
| 0x5E | 0x5E | RIRBSIZE | same encoding as CORBSIZE |
| 0x70 | 0x73 | DPLBASE | DMA position buffer, lower 32 bits, 128-byte aligned |
| 0x74 | 0x77 | DPUBASE | DMA position buffer, upper 32 bits |

**GCTL.CRST is the whole reset protocol** (§3.3.7): write 0, then read 0 back; write 1, then
read 1 back. Before writing 0, `CORBRUN` and every stream `RUN` must be verified 0. While
`CRST` reads 0 most registers return their defaults and writes are ignored -- the exceptions
are `WAKEEN` and `STATESTS`, cleared only by a power-on reset.

## Stream descriptors: 8 registers, 0x20 bytes apart

Descriptor *n* starts at `0x80 + 0x20 * n`. This is the stride F-114 and F-115 already use.

| Delta | Symbol | Width | Notes |
| :--- | :--- | :--- | :--- |
| +0x00 | SDnCTL | 3 | bit 0 `SRST`, bit 1 `RUN`, bit 19 `DIR` (bidirectional engines), bits 23:20 `STRM` = the stream tag |
| +0x03 | SDnSTS | 1 | bit 5 `FIFORDY`, bit 4 `DESE` (RW1C), bit 3 `FIFOE` (RW1C), bit 2 `BCIS` (RW1C) |
| +0x04 | SDnLPIB | 4 | link position in the current buffer, bytes |
| +0x08 | SDnCBL | 4 | cyclic buffer length, bytes |
| +0x0C | SDnLVI | 2 | last valid index, in **entries** |
| +0x10 | SDnFIFOS | 2 | FIFO size |
| +0x12 | SDnFMT | 2 | format: bits 3:0 channels-1, bits 6:4 sample size, bits 10:8 rate, bit 14 base rate |
| +0x18 | SDnBDPLBASE | 4 | BDL lower base, 128-byte aligned `[to verify: §3.3.42 offset 18h]` |
| +0x1C | SDnBDPUBASE | 4 | BDL upper base `[to verify: §3.3.43 offset 1Ch]` |

Two rules the unit tests cannot see but the hardware enforces:

- `SRST` must be set, read back as 1, cleared, read back as 0, and `RUN` must be 0 before it is
  set (§3.3.35). A stream programmed without the reset round trip may work on QEMU and fail on
  real silicon.
- Stopping a stream means clearing `RUN` and **reading it back as 0**; the engine finishes the
  current frame first, which the spec bounds at 40 µs (§4.5.4). That is the deadline a
  `hda_stream_stop` must respect, and the reason ET-09 exists.

## Buffer descriptor list and entries (§3.6.4, §4.4.1.1)

- The BDL must start on a **128-byte boundary**, and so must the CORB and RIRB (§4.4.1.1,
  §4.4.2). Our `kmalloc` payload is 8 mod 16, so the alignment is done by hand, as with
  `thread_t`.
- One entry, 16 bytes: `u64 address`, `u32 length`, `u32 flags` with bit 0 = `IOC`
  (interrupt on completion) `[to verify: §3.6.4 Table 51]`. Only the last entry of a write
  carries `IOC`, which is what F-115 already decided.
- `SDnLVI` indexes **entries**, not bytes; `SDnCBL` counts **bytes**.

## The CORB/RIRB exchange (§3.6.2, §3.6.5, §4.4.2.2, §7)

A command is one 32-bit word written into the CORB at `CORBWP`, then `CORBWP` is advanced.
The response appears in the RIRB, and `RIRBWP` counts **two dwords per entry**, so the byte
offset of an entry is `(index & 7) * 8` for a 256-entry ring. `RIRBWP` is 8 bits and has no
automatic reset, which is why the first initialisation writes bit 15.

Command word layout `[to verify: §7.3.1 Figure 26]`: codec address in bits 31:28, the verb
in 27:8 (12-bit verb) or 27:16 (4-bit verb + 8-bit payload), payload in 7:0.

**Codec address 0 is valid and is the usual one** on a single-codec machine; `STATESTS` bit 0
says whether SDI0 has one. A driver that assumes codec 1 exists fails on most laptops.

## What none of this tells you (and the codec file tries to)

The controller is standard; the **codec's widget tree is not**. §7 defines the verbs that
describe it, and the next file is that walk.
