#!/usr/bin/env bash
# Checks FEX in an installed Darling on an arm64 host: runs the x86_64 slice of a program that is in
# the packages and prints x86_64. Run as an ordinary user; DPREFIX chooses the prefix, as usual.
set -euo pipefail
fail() { echo "FAIL: $*" >&2; exit 1; }
[[ $(uname -m) = aarch64 ]] || fail "only arm64 hosts emulate x86_64, this is $(uname -m)"
[[ $EUID -ne 0 ]] || fail 'run it as an ordinary user'
# larger pages need muvm, which this does not cover
[[ $(getconf PAGESIZE) = 4096 ]] || fail "FEX needs 4096 byte pages, this host has $(getconf PAGESIZE)"

# The machine type bash was compiled for, per slice. uname -m cannot tell: under FEX it reports the
# host's CPU. BASH_VERSINFO is read-only, so the environment cannot set it.
slice() { # <arch>
	timeout 600 darling shell arch "-$1" /bin/bash -c 'echo "slice:${BASH_VERSINFO[5]}"' |
		tr -d '\r' | sed -n 's/^slice:\([^-]*\)-.*/\1/p'
}
native=$(slice arm64) || fail 'the arm64 slice does not run'
[[ $native = aarch64 ]] || fail "the arm64 slice says '$native'"
emulated=$(slice x86_64) || fail 'the x86_64 slice does not run'
[[ $emulated = x86_64 ]] || fail "the x86_64 slice says '$emulated'"
echo "$emulated"
echo "for information, uname -m in the x86_64 slice: $(timeout 600 darling shell arch -x86_64 /bin/bash -c 'uname -m' | tr -d '\r' || true)"
