#!/bin/sh
# The newest glibc symbol version each release file asks for, refused above
# MAX (release.mk's RELEASE_GLIBC_MAX, issue #127): a file runs on no glibc
# older than that.
#
#   tools/release/glibc-floor.sh MAX FILE...
#
# An archive (.a) names no versions, the link of its host does: the whole of
# it is linked into an executable here and that is read, so every object
# counts and not only those one host pulls in. LIBS is what the link needs
# beside it.
set -eu
max=${1:?usage: glibc-floor.sh MAX FILE...}; shift
[ $# -gt 0 ] || { echo "usage: glibc-floor.sh MAX FILE...: no file to check" >&2; exit 2; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
bad=0
for f in "$@"; do
    elf=$f
    case $f in *.a)
        echo 'int main(void) { return 0; }' > "$tmp/main.c"
        # muldefs: each Rust archive merged in carries its own copy of std.
        ${CC:-cc} -o "$tmp/whole" "$tmp/main.c" -Wl,-z,muldefs -Wl,--whole-archive "$f" -Wl,--no-whole-archive \
            ${LIBS-} > "$tmp/log" 2>&1 || { cat "$tmp/log"; echo "glibc-floor: $f does not link whole" >&2; exit 1; }
        elf=$tmp/whole ;;
    esac
    objdump -T "$elf" > "$tmp/syms"
    # "VERSION SYMBOL" of each versioned glibc symbol, the newest last.
    sed -n 's/.*[( ]GLIBC_\([0-9][0-9.]*\))\{0,1\} *\(.*\)$/\1 \2/p' "$tmp/syms" | sort -Vu > "$tmp/want"
    floor=$(tail -n 1 "$tmp/want" | cut -d' ' -f1)
    [ -n "$floor" ] || { echo "glibc-floor: $f names no glibc symbol version" >&2; exit 1; }
    echo "glibc floor: GLIBC_$floor (at most $max) $f"
    [ "$(printf '%s\n' "$floor" "$max" | sort -V | tail -n 1)" = "$max" ] && continue
    bad=1
    echo "glibc-floor: $f needs a glibc above $max:" >&2
    while read -r v sym; do
        [ "$(printf '%s\n' "$v" "$max" | sort -V | tail -n 1)" = "$max" ] || echo "  $sym (GLIBC_$v)" >&2
    done < "$tmp/want"
done
exit $bad
