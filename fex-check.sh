#!/usr/bin/env bash
# Checks FEX in an installed Darling on an arm64 host: runs the x86_64 slice of a program that is in
# the packages and prints x86_64. Run as an ordinary user; DPREFIX chooses the prefix, as usual.
set -euo pipefail
fail() { echo "FAIL: $*" >&2; exit 1; }
[[ $(uname -m) = aarch64 ]] || fail "only arm64 hosts emulate x86_64, this is $(uname -m)"
[[ $EUID -ne 0 ]] || fail 'run it as an ordinary user'
# larger pages need muvm, which this does not cover
[[ $(getconf PAGESIZE) = 4096 ]] || fail "FEX needs 4096 byte pages, this host has $(getconf PAGESIZE)"

# The machine type bash was compiled for, per slice. BASH_VERSINFO is read-only, so the environment
# cannot set it.
slice() { # <arch>
	timeout -k 5 120 darling shell arch "-$1" /bin/bash -c 'echo "slice:${BASH_VERSINFO[5]}"' |
		tr -d '\r' | sed -n 's/^slice:\([^-]*\)-.*/\1/p'
}
native=$(slice arm64) || fail 'the arm64 slice does not run'
[[ $native = aarch64 ]] || fail "the arm64 slice says '$native'"
emulated=$(slice x86_64) || fail 'the x86_64 slice does not run'
[[ $emulated = x86_64 ]] || fail "the x86_64 slice says '$emulated'"
echo "$emulated"
# arch again: a universal program that is started from bash runs as arm64
machine=$(timeout -k 5 120 darling shell arch -x86_64 /usr/bin/uname -m | tr -d '\r') || fail 'uname does not run'
[[ $machine = x86_64 ]] || fail "uname -m in the x86_64 slice says '$machine'"
echo "uname -m: $machine; for information, started from the x86_64 bash: $(timeout -k 5 120 darling shell arch -x86_64 /bin/bash -c 'uname -m' | tr -d '\r' || true)"
# job control: process groups, signals and wait
jobs=$(timeout -k 5 120 darling shell arch -x86_64 /bin/bash -c 'set -m; sleep 30 & kill %1; wait %1; echo "status:$?"' 2>&1 | tr -d '\r') || fail 'job control does not run'
[[ $jobs = *status:143* ]] || fail "job control says '$jobs'"
echo "$jobs"
trapped=$(timeout -k 5 120 darling shell arch -x86_64 /bin/bash -c 'trap "echo trapped" TERM; kill $$; sleep 1; echo end' | tr -d '\r' | tr '\n' ' ') || fail 'trap does not run'
[[ $trapped = 'trapped end ' ]] || fail "trap says '$trapped'"
loop=$(timeout -k 5 120 darling shell arch -x86_64 /bin/bash -c '(while :; do :; done) & p=$!; sleep 2; kill $p; wait $p; echo "status:$?"' 2>&1 | tr -d '\r') || fail 'a busy process does not stop'
[[ $loop = *status:143* ]] || fail "the busy process says '$loop'"
echo 'signals work'
