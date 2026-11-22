#!/usr/bin/env bash
# Run every case of the bench_perf_*.tcl files (tests/client/perfbench.tcl),
# each measurement in an interpreter of its own under PERF_TIMEOUT seconds
# (default 600), PERF_JOBS at a time (default 4: timings beside a loaded
# machine are worth less). In the build image, from the checkout root:
#
#   docker/run.sh bash -c 'cd /src && tests/client/perfbench.sh > _build/perf.tsv'
#
# Arguments choose files (default: all). One line per measurement on
# stdout, perfbench.tcl's; a measurement that ran out of time prints its
# milliseconds as `>LIMIT`, one that failed as `error`.
set -uo pipefail
cd "$(dirname "$0")"
limit=${PERF_TIMEOUT:-600}
jobs=${PERF_JOBS:-4}
files=("$@")
[ "${#files[@]}" -gt 0 ] || files=(bench_perf_*.tcl)

one() {
    local file=$1 id=$2 size=$3 title=$4 limit=$5 out rc
    # The status taken inside the substitution: after `out=$(a | b)`,
    # PIPESTATUS holds b's alone, so a timeout read as a plain failure.
    out=$(PERF_ONLY=$id PERF_SIZE=$size timeout "$limit" tclsh9.0 "$file" 2>/dev/null; echo "rc=$?")
    rc=${out##*rc=}
    out=$(printf '%s\n' "$out" | grep -a '^perf	')
    if [ -n "$out" ]; then
        printf '%s\n' "$out"
    elif [ "$rc" = 124 ]; then
        printf 'perf\t%s\t%s\t-\t>%s000\t%s\n' "$id" "$size" "$limit" "$title"
    else
        printf 'perf\t%s\t%s\t-\terror\t%s\n' "$id" "$size" "$title"
    fi
}
export -f one

for f in "${files[@]}"; do
    PERF_LIST=1 tclsh9.0 "$f" 2>/dev/null | while IFS=$'\t' read -r id title; do
        [ -n "$id" ] || continue
        for size in small big insane; do
            printf '%s\0%s\0%s\0%s\0%s\0' "$f" "$id" "$size" "$title" "$limit"
        done
    done
done | xargs -0 -n 5 -P "$jobs" bash -c 'one "$@"' _
