#!/usr/bin/env bash
# usage, as root after "run.sh setup": root.sh <build> <logs> <test name>...
# runs tests an earlier guest-test run compiled as root in the guest, on the nightly and with the overlay
set -euo pipefail
here=$(dirname "$(realpath "$0")")
build=$(realpath "$1"); mkdir -p "$2" /work; logs=$(realpath "$2"); shift 2
cp -R "$build/t" /work/; chmod -R a+rx /work
cpu=$(uname -m); cpu=${cpu/aarch64/arm64}
guest() { timeout -k 10 "$1" env DPREFIX="/prefix/root-$arm" PATH="$PATH:/opt/darling/bin" darling "${@:2}" < /dev/null; }
bad=0
for arm in before after; do
	[[ $arm == before ]] || tar -xf "$build/overlay.tar" -C / --keep-directory-symlink --no-overwrite-dir
	guest 300 shell id > "$logs/$arm-id.log" 2>&1 || echo "$arm: no boot"
	cat "$logs/$arm-id.log"
	for name; do
		nn=$(awk -v n="$name" '{ f = $2; sub(/.*\//, "", f); sub(/\.[^.]*$/, "", f); if (f == n) printf "%02d", NR }' "$here/tests")
		bin=/work/t/$cpu/$nn run=()
		[[ -n $nn && -f $bin ]] || { echo "$arm $name not-compiled" | tee -a "$logs/results"; bad=1; continue; }
		grep -qE "/$name\.sh( |$)" "$here/tests" && run=(sh)
		rc=0; guest 90 shell "${run[@]}" "/Volumes/SystemRoot$bin" > "$logs/$arm-$name.log" 2>&1 || rc=$?
		! grep -qi skip "$logs/$arm-$name.log" || rc="$rc, skipped rows"
		echo "$arm $name exit $rc" | tee -a "$logs/results"
		tail -15 "$logs/$arm-$name.log"
		[[ $arm == before || $rc == 0 ]] || bad=1
	done
	guest 60 shutdown > /dev/null 2>&1 || :
	pkill -KILL darlingserver || :; sleep 2
done
exit $bad
