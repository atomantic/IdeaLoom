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
    Ideator/Models/{Category,FlexibleCategory,Prompt,PromptPack,IdeaList,LibrarySnapshot}.swift \
    Ideator/Services/{LibraryStore,PersistenceManager}.swift \
    Tools/LibraryBenchmark/{Dependencies,main}.swift -o "$build/benchmark"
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
