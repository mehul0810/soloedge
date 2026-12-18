#!/bin/bash
# All records and rendezvous files live under a new scratch directory.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/soloedge-writers.XXXXXX")
xcrun swiftc -package-name SoloLedgerPrototype -target arm64-apple-macosx15.0 -swift-version 6 -warnings-as-errors \
    Sources/LedgerCore/*.swift Verification/WriterConcurrencySmoke.swift -o "$out/probe"
probe=$out/probe

wait_ready() {
    local n=0
    until test -f "$1"; do
        sleep 0.03
        n=$((n + 1))
        test "$n" -lt 400
    done
}

# Both first-save writers read an absent ledger before either tries to save.
first=$out/first.soloedge.json
"$probe" append "$first" 10 "$out/first-a" "$out/start-first" >"$out/result-a" & a=$!
"$probe" append "$first" 20 "$out/first-b" "$out/start-first" >"$out/result-b" & b=$!
wait_ready "$out/first-a"
wait_ready "$out/first-b"
touch "$out/start-first"
wait "$a"; wait "$b"
test "$(grep -xc 'saved' <(cat "$out/result-a" "$out/result-b"))" = 1
test "$(grep -Ec '^(stale|busy)$' <(cat "$out/result-a" "$out/result-b"))" = 1
case "$("$probe" amounts "$first")" in 10|20) ;; *) exit 1 ;; esac
echo "Simultaneous first saves: exactly one commit; the other never overwrote it."

# B takes a revision before A saves; B's rejected write is byte-for-byte read-only.
existing=$out/existing.soloedge.json
"$probe" init "$existing"
"$probe" append "$existing" 20 "$out/second-b" "$out/start-b" >"$out/stale-result" & b=$!
wait_ready "$out/second-b"
touch "$out/start-a"
test "$("$probe" append "$existing" 10 "$out/second-a" "$out/start-a")" = saved
hold=$(shasum -a 256 "$existing")
touch "$out/start-b"
wait "$b"
test "$(cat "$out/stale-result")" = stale
test "$("$probe" amounts "$existing")" = 10
test "$hold" = "$(shasum -a 256 "$existing")"
echo "Stale save rejected after a competing write; original amount and file hash preserved."

# A locked directory does not block read-only exports, and termination clears the lock.
"$probe" hold-lock "$existing" "$out/locked" & holder=$!
trap 'kill "$holder" >/dev/null 2>&1 || true' EXIT
wait_ready "$out/locked"
test "$("$probe" append "$existing" 30 "$out/second-c" "$out/start-a")" = busy
test "$("$probe" amounts "$existing")" = 10
"$probe" backup "$existing" "$out/backup.soloedge.json"
cmp "$existing" "$out/backup.soloedge.json"
kill -KILL "$holder"
wait "$holder" 2>/dev/null || true
trap - EXIT
test "$("$probe" append "$existing" 30 "$out/after-close" "$out/start-a")" = saved
test "$("$probe" amounts "$existing")" = "10,30"
echo "A held lock rejects writing without blocking a backup. Process exit released it; reopen and retry preserved both expenses."
