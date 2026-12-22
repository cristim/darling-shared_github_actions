#!/usr/bin/env bash
# Prints how a background job ends after SIGTERM, for both slices of bash. Never fails.
run() { # <name> <arch> <script>
	local s=$(date +%s.%N) out
	out=$(timeout 100 darling shell arch "-$2" /bin/bash -c "$3" 2>&1 | tr -d '\r' | tr '\n' '|')
	printf '%-34s %-7s %5.1f s  %s\n' "$1" "$2" "$(echo "$(date +%s.%N) - $s" | bc)" "$out"
}
for a in arm64 x86_64; do
	run 'kill at once, set -m' $a 'set -m; sleep 8 & kill %1; wait %1; echo "status:$?"'
	run 'kill after 2 s, set -m' $a 'set -m; sleep 8 & sleep 2; kill %1; wait %1; echo "status:$?"'
	run 'kill after 2 s, by pid' $a 'sleep 8 & p=$!; sleep 2; kill $p; echo "kill:$?"; wait $p; echo "status:$?"'
	run 'x86_64 sleep, by pid' $a 'arch -x86_64 /bin/sleep 8 & p=$!; sleep 2; kill $p; wait $p; echo "status:$?"'
	run 'KILL after 2 s, by pid' $a 'sleep 8 & p=$!; sleep 2; kill -9 $p; wait $p; echo "status:$?"'
	run 'exit code of a child' $a 'bash -c "exit 7"; echo "status:$?"; (exit 5) & wait $!; echo "status:$?"'
	run 'trap in bash' $a 'trap "echo trapped" TERM; kill $$; sleep 1; echo end'
	run 'subshell loop, by pid' $a '(while :; do :; done) & p=$!; sleep 2; kill $p; wait $p; echo "status:$?"'
	run 'process groups' $a 'set -m; sleep 3 & ps -o pid,pgid,command 2>&1 | tail -4; wait'
done
