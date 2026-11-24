#!/bin/sh
# Run `dashy --bench` several times and keep the median of each metric, or compare two such files.
#
#   scripts/bench.sh run [N] [OUT] [bench args...]   release build, N runs (default 3), medians + raw runs in OUT
#   scripts/bench.sh compare BEFORE AFTER             per metric: before, after and the change in percent
#
# Metric lines are `name: value unit`; lines starting with `#` are comments (the raw runs are kept as comments).
# Example: scripts/bench.sh run 3 /tmp/after.txt --bench-only replay,stream
set -eu
cd "$(dirname "$0")/.."

case "${1:-}" in
run)
    shift
    n=${1:-3}; [ $# -gt 0 ] && shift
    out=${1:-/tmp/dashy-bench.txt}; [ $# -gt 0 ] && shift
    tmp=$(mktemp -d /tmp/dashy-bench-runs.XXXXXX)
    swift build -c release --build-system native --product dashy >"$tmp/build.log" 2>&1 || { tail -20 "$tmp/build.log"; exit 1; }
    i=1
    while [ "$i" -le "$n" ]; do
        echo "run $i of $n" >&2
        .build/release/dashy --bench --bench-out "$tmp/run$i.txt" "$@" >/dev/null
        i=$((i + 1))
    done
    {
        echo "# dashy --bench median of $n runs, $(date '+%Y-%m-%d %H:%M %Z')"
        grep '^# machine' "$tmp/run1.txt" || true
        grep '^# replay log' "$tmp/run1.txt" || true
        # Median per metric, in the order of the first run.
        awk '
            /^#/ || !/: / { next }
            {
                name = $1; sub(/:$/, "", name)
                if (!(name in cnt)) { order[++m] = name; unit[name] = $3 }
                vals[name, ++cnt[name]] = $2 + 0
            }
            END {
                for (k = 1; k <= m; k++) {
                    nm = order[k]; c = cnt[nm]
                    for (i = 1; i <= c; i++) v[i] = vals[nm, i]
                    for (i = 2; i <= c; i++) { x = v[i]; j = i - 1; while (j > 0 && v[j] > x) { v[j + 1] = v[j]; j-- } v[j + 1] = x }
                    med = (c % 2) ? v[(c + 1) / 2] : (v[c / 2] + v[c / 2 + 1]) / 2
                    if (med == int(med)) printf "%s: %d %s\n", nm, med, unit[nm]
                    else printf "%s: %.1f %s\n", nm, med, unit[nm]
                }
            }' "$tmp"/run*.txt
        i=1
        while [ "$i" -le "$n" ]; do
            echo "#"
            echo "# raw run $i"
            sed 's/^/# /' "$tmp/run$i.txt"
            i=$((i + 1))
        done
    } >"$out"
    rm -rf "$tmp"
    grep -v '^#' "$out"
    echo "wrote $out" >&2
    ;;
compare)
    [ $# -eq 3 ] || { echo "usage: $0 compare BEFORE AFTER" >&2; exit 2; }
    awk '
        /^#/ || !/: / { next }
        { name = $1; sub(/:$/, "", name) }
        FNR == NR { before[name] = $2; unit[name] = $3; order[++m] = name; next }
        { after[name] = $2; if (!(name in before)) { order[++m] = name; unit[name] = $3 } }
        END {
            printf "%-44s %14s %14s %9s\n", "metric", "before", "after", "change"
            for (k = 1; k <= m; k++) {
                nm = order[k]
                b = (nm in before) ? before[nm] : "-"; a = (nm in after) ? after[nm] : "-"
                ch = (b != "-" && a != "-" && b + 0 != 0) ? sprintf("%+.1f%%", (a - b) / b * 100) : ""
                printf "%-44s %14s %14s %9s  %s\n", nm, b, a, ch, unit[nm]
            }
        }' "$2" "$3"
    ;;
*)
    sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
