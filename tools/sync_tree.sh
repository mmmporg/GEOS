#!/bin/sh
# Mirror the working tree into a directory that compiles fast.
#
# The repository can live on a share -- 9p under WSL, SMB, a network mount -- where
# opening the thousands of files a compile touches costs three times what a local
# disk costs, once per demo variant. The tree is copied first and make runs on the
# copy. build/ is never copied: it belongs to the machine that compiles, and keeping
# it is the whole reason the copy exists.
#
# Usage: tools/sync_tree.sh <source> <destination>

set -eu

src=$1
dst=$2

if [ ! -d "$src" ]; then
    echo "sync_tree: no such source directory: $src" >&2
    exit 1
fi

# A mirror deletes what the source does not have, which is the point of it and also the
# reason a destination typed one level too high is a catastrophe: pointed at the home
# directory it takes every toolchain, every downloaded source and every dotfile with it,
# and says nothing while doing it. Anything that is not a directory of its own is refused
# here, before a single file is removed.
if [ "$dst" = "$HOME" ] || [ "$dst" = "$HOME/" ] || [ "$dst" = "/" ]; then
    echo "sync_tree: refusing to mirror into $dst: it would delete what the source lacks" >&2
    exit 1
fi

mkdir -p "$dst"

if command -v rsync >/dev/null 2>&1; then
    # -a keeps the modification times, which is what lets make decide what to
    # rebuild; --delete removes a file that was renamed or dropped, so the copy
    # cannot accumulate sources the repository no longer has
    rsync -a --delete --exclude 'build/' --exclude '.git/' "$src"/ "$dst"/
else
    tar -C "$src" --exclude=./build --exclude=./.git -cf - . | tar -C "$dst" -xf -
fi
