# The codec: why an unknown one can still make sound

Source: **Intel HDA spec 1.0a** §7.1 (codec states and the `STATESTS` handshake), §7.3 (verbs),
plus the parameter IDs a discovery needs. Fetched 2026-12-31 for the register half; the verb
numbers below carry `[to verify: §7.3.4 Table 111]` where the fetch did not confirm them.

## The claim this file exists to support

A HDA codec is **self-describing**. It exposes a parameterised tree of *widgets*: a node
address (which is its index in the tree), a widget type, capabilities, and a connection list
of its neighbours. Everything a driver needs to route audio -- which converter feeds which pin,
which pin is the speaker -- is readable through `GET PARAMETER` and the connection list. A
codec whose datasheet we have never seen can therefore be driven **generically**, provided we:

1. discover the tree instead of hard-coding addresses;
2. use only standard verbs;
3. fall back to conservative settings (48 kHz, 16-bit, stereo, mute off, volume at 0 dB
   "as is") when a capability field is absent or reads zero.

That is exactly the fallback F-110 needs, and it is why the codec datasheet is a **quirk**
document here, not a prerequisite.

## The discovery walk

Node 0 is the codec's root; its parameters describe the function groups it contains.

| Step | Verb / parameter | What it gives |
| :--- | :--- | :--- |
| 1 | `GET PARAMETER` node 0, param `0x04` SUBORDINATE_NODE_COUNT | how many child nodes the root has |
| 2 | `GET PARAMETER` node 0, param `0x05` FUNCTION_GROUP_TYPE | (12-bit) `0x01` = Audio Function Group |
| 3 | `GET PARAMETER` AFG, param `0x04` | number of widgets inside the group |
| 4 | `GET PARAMETER` AFG, param `0x08` AUDIO_WIDGET_CAP | 32-bit capability word, see below |
| 5 | `GET PARAMETER` widget, param `0x0A` PCM_SIZE_RATES / `0x0B` STREAM_FORMATS | which rates and formats the converter accepts |
| 6 | `GET PARAMETER` widget, param `0x0C` PIN_CAP | pin capabilities; decode presence-detect and output/input ability |
| 7 | `GET PARAMETER` widget, param `0x0E` CONN_LIST_LEN | length of the connection list |
| 8 | `GET CONNECTION LIST ENTRY` | the neighbours, one per 32-bit word, two entries when bit 7 of the list length is set |
| 9 | `GET CONFIG DEFAULT` node = pin widget, param `0xF1C` | the **pin configuration default**, 32 bits: port connectivity (31:30), default device (29:24), connection type (23:20), location (19:16), colour, sequence |

`[to verify: §7.3.4 Table 111 for the exact 12-bit verb codes of GET PARAMETER, GET
CONNECTION LIST ENTRY and GET CONFIG DEFAULT, and §7.1.2 for the parameter IDs.]` The repo's
`hda.h` already names the verbs it uses (`HDA_VERB_NODE`, `HDA_VERB_*`); the discovery must
use those names, not new literals, so that one file says what the verb set is.

**The connection list is walked *downstream*:** a converter (widget type `0x0`) is what the
stream feeds, a pin complex (`0x4`) is what leaves the machine, and a mixer (`0x3`) or selector
(`0x2`) in between is plumbing. The generic path is: pick an output-capable pin whose config
default says *speaker* or *headphone*, walk its connection list down to a converter, and
program that converter's stream and format. No datasheet is needed for that; the tree says it.

## Widget type, from the capability word (param `0x08`)

Bits 31:20 of the widget capability are the type: `0x0` audio output converter, `0x1` audio
input converter, `0x2` audio mixer, `0x3` audio selector, `0x4` pin complex, `0x5` power widget,
`0x6` volume knob, `0x7` beep generator, `0x8` vendor specific `[to verify: §7.1 Table 23]`.
A generic driver that meets a type it does not know **ignores that node and keeps walking**,
which is the whole point: unknown hardware degrades, it does not stop.

## What goes in the quirk table instead

`kernel/drivers/audio/hda/include/hda_quirks.h` (new, added during development) holds, keyed by
`(vendor id, device id, subsystem id)` from `GET PARAMETER 0x0F` / the root's vendor and device
parameters:

| Quirk | Why it cannot be generic |
| :--- | :--- |
| `EAPD` required on a pin | the external amplifier on laptop speakers is powered by a vendor verb (`SET EAPD/BTL`); a codec that needs it is silent without it and its datasheet says so |
| jack presence through GPIO instead of `PIN_SENSE` | needs the GPIO mask and the vendor verb |
| pin config default all zeros | some BIOSes never write the defaults; the table supplies the ones the OEM meant |
| unsupported standard verb | a codec that answers `0x7` (not supported) to a verb the generic walk assumes |
| converter format restriction | a converter that only accepts its own base rate |

Everything in that table is discovered by **testing on the machine**, not by reading a spec.
That is why this is the one part of audio that waits for the real Arch machine -- and why the
generic path has to be written first: without it, the table has nothing to fall back from.

## State, and the one handshake that must not be skipped

`solicited` responses and `unsolicited` events share the RIRB. A codec announces itself after
reset by an unsolicited response; `STATESTS` says which SDI line holds a codec at all. The
controller's `INTSTS` bit per stream, plus `RIRBCTL.RINTCTL`, decide whether the codec wakes
the CPU or is polled. GEOS polls (F-113 has a time bound), which is the honest choice until
`hda_irq` (F-117) owns the vector.
