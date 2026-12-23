#!/usr/bin/env bash
# usage, as root in the CI container after "run.sh setup": speed.sh <build> <logs> <test name> <rounds>
# measures the nightly and the overlay in turns, so that drift of the machine hits both alike
set -euo pipefail
here=$(dirname "$(realpath "$0")")
build=$(realpath "$1"); mkdir -p "$2" /work; logs=$(realpath "$2"); name=$3
cp -R "$build/t" /work/; chmod -R a+rx /work
cpu=$(uname -m); cpu=${cpu/aarch64/arm64}
nn=$(awk -v n="$name" '{ f = $2; sub(/.*\//, "", f); sub(/\.[^.]*$/, "", f); if (f == n) printf "%02d", NR }' "$here/tests")
bin=/work/t/$cpu/$nn; [[ -n $nn && -f $bin ]]
cp -a /opt/darling /opt/darling-before
tar -xf "$build/overlay.tar" -C / --keep-directory-symlink --no-overwrite-dir
mv /opt/darling /opt/darling-after
guest() { timeout -k 10 "$1" runuser -u tester -- env DPREFIX="/prefix/speed-$arm" PATH="$PATH:/opt/darling/bin" darling "${@:2}" < /dev/null; }
nproc; grep -m1 'model name' /proc/cpuinfo || :
for ((i = 1; i <= $4; i++)); do
	order=(before after); ((i % 2)) || order=(after before)
	for arm in "${order[@]}"; do
		mv "/opt/darling-$arm" /opt/darling
		guest 300 shell true > /dev/null 2>&1 || echo "$arm: no boot"
		guest 200 shell "/Volumes/SystemRoot$bin" > "$logs/$i-$arm.log" 2>&1 || echo "$arm round $i failed"
		guest 60 shutdown > /dev/null 2>&1 || :
		pkill -KILL -u tester || :; sleep 2
		mv /opt/darling "/opt/darling-$arm"
	done
done
awk -F'  +' '/ ns$/ { arm = FILENAME ~ /before/ ? "b" : "a"; v[$1, arm] = v[$1, arm] " " $2 + 0; k[$1] = 1 }
	END { for (n in k) print n "\n  before:" v[n, "b"] "\n  after: " v[n, "a"] }' "$logs"/*.log | tee "$logs/summary"
