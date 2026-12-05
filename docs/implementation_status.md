# Implementation status

State of the repository, updated at the end of every unit (AR-10, PD-09).

## M0 - boot, image, serial

| Unit | Function | File | Test | State |
| :--- | :--- | :--- | :--- | :--- |
| F-001 | `_start` | `boot/asm/boot.asm` | `tests/unit_test.sh F-001` | written, awaiting user run |
| F-002 | `enable_sse` | `boot/asm/boot.asm` | not written | pending |
| F-003 | `build_page_tables` | `boot/asm/paging.asm` | not written | pending |
| F-004 | `enable_long_mode` | `boot/asm/paging.asm` | not written | pending |

## Working environment

The repository was created from the five reference documents only. No prior source
tree was available, so nothing existing had to be confronted with the cahier des
charges section 5, and none of the listed deviations applied: there was no `abi/`,
no `kernel/exec/`, no `direct_` audio naming to rename, no duplicate docs.

Directories listed in the target tree but not yet needed by any written unit are
created empty and filled when their milestone opens.

## Verified

Nothing yet. The boot path is written, not yet run on this machine.