#!/usr/bin/env bash
# usage, as root after "run.sh setup": diag.sh <build> <logs>
set -euo pipefail
build=$(realpath "$1")
mkdir -p "$2" /cores /work/new /work/old
logs=$(realpath "$2")
# a crashing guest process resolves the core path inside its own root
mkdir -p /opt/darling/libexec/darling/cores
chmod 777 /cores /opt/darling/libexec/darling/cores
chmod a+rx /work
root=/opt/darling/libexec/darling
libs=$root/usr/lib/system
echo '/cores/%e.%p' > /proc/sys/kernel/core_pattern || echo "core_pattern is read-only"

tar -xf "$build/overlay.tar" -C /work/new
# the nightly's copy of every file the overlay replaces
(cd /work/new && find . ! -type d -printf '%P\0') > /work/files
(cd / && while IFS= read -r -d '' f; do if [[ -e $f || -L $f ]]; then printf '%s\0' "$f"; fi; done < /work/files) > /work/existing
tar -C / --null -T /work/existing -cf /work/old.tar

nightly() { # back to the plain nightly
	(cd / && xargs -0 rm -f < /work/files)
	tar -xf /work/old.tar -C / --keep-directory-symlink --no-overwrite-dir
}
overlay() { tar -xf "$build/overlay.tar" -C / --keep-directory-symlink --no-overwrite-dir; }
take() { # <new|old> <library>...
	local from=$1 lib path
	shift
	for lib; do
		path=$libs/$lib.dylib
		[[ $lib != dyld ]] || path=$root/usr/lib/dyld
		if [[ $from == new ]]; then cp -a "/work/new$path" "$path"; else tar -xf /work/old.tar -C / "${path#/}"; fi
	done
}
guest() { # <seconds> <prefix> <arguments>...
	local s=$1 p=$2
	shift 2
	timeout -k 5 "$s" runuser -u tester -- env DPREFIX="/prefix/$p" DSERVER_LOG_LEVEL="${level:-err}" PATH="$PATH:/opt/darling/bin" darling "$@" < /dev/null
}
stop() {
	guest 15 "$1" shutdown > /dev/null 2>&1 || :
	pkill -KILL -u tester || :
	sleep 1
}
processes() {
	local p
	ps -eo pid,ppid,user,stat,wchan:30,etimes,args --forest
	for p in $(pgrep -u tester; pgrep darlingserver; pgrep mldr; pgrep launchd); do
		[[ -d /proc/$p ]] || continue
		echo "== $p $(tr '\0' ' ' < "/proc/$p/cmdline" || :)"
		grep -E '^(Name|State|Threads|SigQ|SigBlk|SigCgt)' "/proc/$p/status" || :
		for t in /proc/"$p"/task/*; do echo "${t##*/} $(cat "$t/wchan" || :) $(cat "$t/syscall" || :)"; done
	done
}
verdict() { # <name>
	local start=$SECONDS state=boots
	guest 40 "$1" shell true > "$logs/$1.log" 2>&1 || state=FAILS
	echo "$1 $state $((SECONDS - start))s" | tee -a "$logs/verdicts.txt"
	stop "$1"
}

verdict 00-nightly

echo "full overlay with logs"
overlay
ulimit -c unlimited
level=debug
guest 100 01-full shell true > "$logs/01-full.log" 2>&1 &
for i in 3 12 40; do
	sleep "$i"
	processes > "$logs/01-full.processes-$i.txt" 2>&1 || :
done
n=0
for p in $(pgrep -u tester || :); do
	((n++ < 12)) || break
	timeout 30 gdb -p "$p" -batch -ex 'info threads' -ex 'thread apply all bt 25' -ex 'thread apply all info registers' -ex 'thread apply all x/6i $pc' \
		> "$logs/01-full.gdb-$p.txt" 2>&1 || :
	cat "/proc/$p/maps" > "$logs/01-full.maps-$p.txt" 2>/dev/null || :
	timeout 4 strace -f -p "$p" -o "$logs/01-full.strace-$p.txt" || :
done
wait || :
stop 01-full
find /prefix/01-full/private/var/log /prefix/01-full/var/log -type f -size -20M -exec cp --backup=numbered {} "$logs/" \; 2>/dev/null || :
dmesg > "$logs/dmesg.txt" 2>&1 || :
for c in /cores/* /prefix/01-full/cores/*; do
	[[ -f $c ]] || continue
	timeout 60 gdb -c "$c" -batch -ex 'info threads' -ex 'thread apply all bt 25' -ex 'info registers' -ex 'x/8i $pc-16' -ex 'info proc mappings' > "$logs/core-${c##*/}.txt" 2>&1 || :
done
ls -la /cores /prefix/01-full/cores 2>&1 | tee "$logs/cores.txt"
ulimit -c 0
level=err

# single libraries: alone on the nightly, and taken out of the overlay
units=(libsystem_kernel libsystem_platform libsystem_pthread libsystem_malloc libdispatch libsystem_info libsystem_notify libcopyfile
	libremovefile libsystem_configuration libsystem_dnssd libsystem_asl libsystem_trace libmacho dyld libdyld)
# all of the libraries without the programs, and the reverse
nightly
take new "${units[@]}"
verdict libs-only
overlay
take old "${units[@]}"
verdict programs-only
for u in "${units[@]}"; do
	nightly
	take new "$u"
	verdict "only-$u"
done
for u in "${units[@]}"; do
	overlay
	take old "$u"
	verdict "without-$u"
done
cat "$logs/verdicts.txt"
