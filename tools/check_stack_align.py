#!/usr/bin/env python3
"""Check stack alignment of the demo routines before every C call.

The C ABI is one sentence: at the `call`, `rsp` must be a multiple of sixteen. A routine
enters with `rsp = 8 (mod 16)`, so whatever its prologue pops must be `8 (mod 16)`. Get
it wrong and the callee still runs, until the compiler decides to use an aligned SSE
store for one of its locals and the machine takes `#GP` -- which is how F-036 broke.

Usage: python3 tools/check_stack_align.py [directory]
Exit status is 0 when every routine is aligned, 1 otherwise.
"""
import glob
import os
import re
import sys

PUSH = re.compile(r"^push\s")
POP = re.compile(r"^pop\s")
SUB = re.compile(r"^sub\s+rsp,\s*(\w+)")
ADD = re.compile(r"^add\s+rsp,\s*(\w+)")
LABEL = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*):$")


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else "boot/asm"
    bad = {}

    for path in sorted(glob.glob(os.path.join(root, "*.asm"))):
        depth = None
        name = None
        with open(path, encoding="utf-8") as handle:
            for raw in handle:
                line = raw.split(";")[0].strip()
                if not line:
                    continue

                match = LABEL.match(line)
                if match:
                    # only the *_run routines are entered by a `call` from C-shaped code
                    if match.group(1).endswith("_run"):
                        depth, name = 0, match.group(1)
                    continue

                if depth is None:
                    continue

                if PUSH.match(line):
                    depth += 8
                elif POP.match(line):
                    depth -= 8
                elif SUB.match(line):
                    depth += int(SUB.match(line).group(1), 0)
                elif ADD.match(line):
                    depth -= int(ADD.match(line).group(1), 0)
                elif line.startswith("call "):
                    if (8 + depth) % 16 != 0:
                        bad.setdefault(os.path.basename(path), set()).add((name, depth))
                elif line.startswith("ret"):
                    depth = None

    if not bad:
        print("ok: every demo routine keeps rsp 16-byte aligned at every call")
        return 0

    for name, entries in sorted(bad.items()):
        for routine, depth in sorted(entries):
            print("%s: %s leaves rsp at %d (mod 16) at a call" % (name, routine, depth))
    return 1


sys.exit(main())
