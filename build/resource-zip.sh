#!/bin/bash
# Run from the populated resource directory. The archive is outside that directory.
archive="$PWD/$1"
standalone=$2
minify=${BAS_MINIFY_LUA:-$2}
mode=
if [[ $standalone == yes && ${XEDGE_PRECOMPILE_LUA,,} == yes ]]; then mode=bytecode; fi
script_dir=$(cd -- "$(dirname -- "$0")" && pwd) || exit 1

# Build a fresh archive beside the destination. A failed traversal, sort or
# compression must leave the previous package intact.
pack_zip() (
    set -o pipefail
    local work file
    work=$(mktemp -d -- "$archive.XXXXXXXX") || exit 1
    trap 'rm -rf -- "$work"' EXIT
    if [[ -n $SOURCE_DATE_EPOCH ]]; then
        if [[ ! $SOURCE_DATE_EPOCH =~ ^[0-9]+$ ]]; then
            echo "SOURCE_DATE_EPOCH must be a nonnegative integer." >&2
            exit 1
        fi
        # Normalize a private copy so links and board staging files stay intact.
        cp -RL . "$work/files" || exit 1
        cd "$work/files" || exit 1
        export TZ=UTC0
        find . -type f -exec touch -m -d "@$SOURCE_DATE_EPOCH" {} + || exit 1
    fi
    # Info-ZIP reads one name per line. Reject ambiguous names and dangling links.
    find -L . \( -type f -o -type l \) -print0 |
        while IFS= read -r -d '' file; do
            if [[ ! -f $file || $file == *$'\n'* || $file == *$'\r'* ]]; then
                printf 'Invalid ZIP input: %q\n' "$file" >&2
                exit 1
            fi
            printf '%s\n' "$file"
        done | LC_ALL=C sort > "$work/list" || exit 1
    zip -9 -q -X -D -MM "$work/resources.zip" -@ < "$work/list" || exit 1
    mv -f -- "$work/resources.zip" "$archive"
)

pack() {
    if [[ $standalone == yes && -n $xlua ]]; then
        "$xlua" "$script_dir/xedgezip.lua" "$archive"
    else
        echo "Creating ZIP with zip (level 9)."
        pack_zip
    fi
}

xlua=
if [[ $standalone != yes && $minify != yes ]]; then
    pack
    exit $?
fi

bundled_xlua="$script_dir/../tools/linux/xlua"
# Git checkouts may not preserve executable permission on the bundled tool.
if [[ -f $bundled_xlua && ! -x $bundled_xlua ]]; then
    chmod +x -- "$bundled_xlua" 2>/dev/null
fi
# PATH can already contain the bundled tool. Keep looking if it cannot run here.
probe="assert(_VERSION=='Lua 5.5' and os.files and os.stat and require('lpeg'))"
if [[ $standalone == yes ]]; then probe+=" assert(ba.openio and ba.mkio)"; fi
while IFS= read -r xlua; do
    if "$xlua" -e "$probe" >/dev/null 2>&1; then break; fi
    xlua=
done < <(printf '%s\n' "$bundled_xlua"; type -aP xlua)

if [[ -z $xlua ]]; then
    if [[ -n $mode ]]; then echo "Xedge bytecode requires a compatible xlua." >&2; exit 1; fi
    echo "Warning: no compatible xlua. Using zip with the original Lua files." >&2
elif [[ -n $mode || $minify == yes ]]; then
    if scratch=$(mktemp -d -- "$PWD.luamin.XXXXXXXX"); then
        trap 'rm -rf -- "$scratch"' EXIT
        if cp -RL . "$scratch" && (cd "$scratch" && "$xlua" "$script_dir/luapack.lua" . "$mode"); then
            (cd "$scratch" && pack)
            exit $?
        fi
    fi
    if [[ -n $mode ]]; then echo "Xedge bytecode build failed." >&2; exit 1; fi
    echo "Warning: Lua minification failed. Packaging original Lua files." >&2
fi
pack
