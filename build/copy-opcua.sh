#!/bin/bash
# Run inside the fresh MakoBuild or XedgeBuild staging directory.
set -eo pipefail
src=../../src/opcua
dst=$PWD/.lua/opcua
case "$1" in
    0|2) echo "Skipping bundled OPC UA."; exit 0 ;;
    1)
        echo "Including full OPC UA."
        mkdir -p "$dst"
        cd "$src"
        find . -type f -name '*.lua' -print0 | while IFS= read -r -d '' file; do
            mkdir -p "$dst/${file%/*}"
            cp "$file" "$dst/$file"
        done
        exit $?
        ;;
    3) echo "Including minimal OPC UA." ;;
    *) echo "BA_ENABLE_LUA_OPCUA must be 0, 1, 2, or 3." >&2; exit 1 ;;
esac

# Each line names a single source directory followed by filename exclusions.
while read -r -a fields; do
    dir=${fields[0]}
    mkdir -p "$dst/$dir"
    for file in "$src/$dir"/*.lua; do
        for pattern in "${fields[@]:1}"; do
            [[ ${file##*/} == $pattern ]] && continue 2
        done
        cp "$file" "$dst/$dir/"
    done
done < "$(dirname "$0")/opcua-min.txt"
