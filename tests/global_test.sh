#!/usr/bin/env bash
# Global test of GEOS.
# Stable across units, modified only on an announced necessity.
# It runs every unit test in creation order and reports one verdict.

set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATUS=0

printf '== GEOS global test ==\n'

printf '\n-- unit tests --\n'
if ! sh "$ROOT/tests/unit_test.sh" all; then
    STATUS=1
fi

printf '\n'
if [ "$STATUS" -eq 0 ]; then
    printf '== global test: GREEN ==\n'
else
    printf '== global test: RED ==\n'
fi

exit "$STATUS"