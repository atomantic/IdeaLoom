#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d)
trap 'rm -f "$build/benchmark" "$build/results"; rmdir "$build"' EXIT

compile=(xcrun swiftc)
run=("$build/benchmark")
if [[ -n "${SIMULATOR_ID:-}" ]]; then
    compile=(xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios18.5-simulator")
    run=(xcrun simctl spawn "$SIMULATOR_ID" "$build/benchmark")
fi

"${compile[@]}" -O -swift-version 5 -whole-module-optimization \
    Ideator/AppEnvironment.swift \
    Ideator/Models/{BestIdea,Category,FlexibleCategory,Prompt,PromptPack,IdeaList,LibrarySnapshot}.swift \
    Ideator/Services/{LibraryStore,PersistenceManager}.swift \
    Tools/LibraryBenchmark/{Dependencies,main}.swift -o "$build/benchmark"
if [[ "${1:-}" == "--cold" ]]; then
    echo '| Lists | Read | Home median / p95 (ms) | Migration (ms) | Peak MiB |'
    echo '|---:|---|---:|---:|---:|'
    for count in 100 1000 10000; do
        "${run[@]}" snapshot "$count"
        "${run[@]}" home "$count"
    done | tee "$build/results"
    awk -F'|' '
        $2 + 0 == 10000 && $3 ~ /snapshot/ { old=$4+0 }
        $2 + 0 == 10000 && $3 ~ /home/ { passed=($4+0 < old/2) }
        END { if (!passed) { print "Cold Home read regression" > "/dev/stderr"; exit 1 } }
    ' "$build/results"
    exit 0
fi
echo '| Lists | Store | Add (ms) | Complete (ms) | Open History (ms) | Reopened History (ms) | Peak MiB |'
echo '|---:|---|---:|---:|---:|---:|---:|'
for count in 100 1000 10000; do
    "${run[@]}" defaults "$count"
    "${run[@]}" sqlite "$count"
done | tee "$build/results"

# Compare like-for-like medians, avoiding a machine-specific wall-clock limit.
awk -F'|' '
    $2 + 0 == 10000 && $3 ~ /defaults/ { edit=$4+0; complete=$5+0; history=$6+0 }
    $2 + 0 == 10000 && $3 ~ /sqlite/ {
        passed=($4+0 < edit && $5+0 < complete && $6+0 < history)
    }
    END { if (!passed) { print "Regression in 10,000-list median latency" > "/dev/stderr"; exit 1 } }
' "$build/results"
