#!/bin/bash
# Run from the populated resource directory. The archive is outside that directory.
archive="$PWD/$1"
pack() { zip -D -X -q -u -r -9 "$archive" .; }

if [[ ${BAS_MINIFY_LUA:-$2} != yes ]]; then
    pack
    exit $?
fi

script_dir=$(cd -- "$(dirname -- "$0")" && pwd) || exit 1
script="$script_dir/luapack.lua"
# PATH can already contain the bundled tool. Keep looking if it cannot run here.
probe="assert(_VERSION=='Lua 5.5' and os.files and os.stat and require('lpeg'))"
while IFS= read -r xlua; do
    if "$xlua" -e "$probe" >/dev/null 2>&1; then break; fi
    xlua=
done < <(printf '%s\n' "$script_dir/../tools/linux/xlua"; type -aP xlua)

if [[ -z $xlua ]]; then
    echo "Warning: no compatible xlua with LPeg. Packaging original Lua files." >&2
elif scratch=$(mktemp -d -- "$PWD.luamin.XXXXXXXX"); then
    trap 'rm -rf -- "$scratch"' EXIT
    if cp -RL . "$scratch" && (cd "$scratch" && "$xlua" "$script" .); then
        (cd "$scratch" && pack)
        exit $?
    fi
    echo "Warning: Lua minification failed. Packaging original Lua files." >&2
else
    echo "Warning: could not stage Lua minification. Packaging original Lua files." >&2
fi
pack
