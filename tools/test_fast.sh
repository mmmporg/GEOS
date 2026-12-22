#!/bin/sh
# Run unit tests on a local copy of the tree.
#
# The repository is mirrored out of its share first (tools/sync_tree.sh), the cross
# toolchain is put on PATH, and each name given is run in its own invocation of
# tests/unit_test.sh, so a failing unit does not stop the ones after it.
#
# Usage: tools/test_fast.sh f049
#        tools/test_fast.sh f045 f046 f047
#        tools/test_fast.sh all
#
# Environment:
#   GEOS_SRC           repository to read (default: the parent of tools/)
#   GEOS_BUILD         local directory to compile in (default: $HOME/geos)
#   GEOS_CROSS         directory holding x86_64-elf-gcc (default: $HOME/cross/bin)
#   GEOS_REBUILD_ALL=1 wipes every variant tree before the run

set -u

here=$(cd "$(dirname "$0")" && pwd)
src=${GEOS_SRC:-$(cd "$here/.." && pwd)}
build=${GEOS_BUILD:-$HOME/geos}
cross=${GEOS_CROSS:-$HOME/cross/bin}

if [ ! -x "$cross/x86_64-elf-gcc" ]; then
    echo "test_fast: no x86_64-elf-gcc in $cross" >&2
    exit 1
fi

PATH="$cross:$PATH"
export PATH

sh "$here/sync_tree.sh" "$src" "$build" || exit 1
cd "$build" || exit 1

# every unit test observes the base image, which is built once and then kept:
# the incremental tree makes this a link and an ISO pack on the runs after
if [ ! -f build/geos.elf ] || [ ! -f build/geos.iso ] || ! make -q build/geos.elf >/dev/null 2>&1; then
    printf 'base image: building it once\n'
    make iso || exit 1
fi

status=0
for spec in "${@:-all}"; do
    printf '\n===== %s =====\n' "$spec"
    if ! bash tests/unit_test.sh "$spec"; then
        status=1
    fi
done

exit "$status"
