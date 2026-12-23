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

trace() { # <name>
	timeout -k 5 70 ./crashtrace runuser -u tester -- env DPREFIX="/prefix/$1" PATH="$PATH:/opt/darling/bin" darling shell true < /dev/null > "$logs/$1.trace.txt" 2>&1 || :
	stop "$1"
	head -40 "$logs/$1.trace.txt"
}
all=(libsystem_kernel libsystem_platform libsystem_pthread libsystem_malloc libdispatch libsystem_info libsystem_notify libcopyfile
	libremovefile libsystem_configuration libsystem_dnssd libsystem_asl libsystem_trace libmacho dyld libdyld)
rest=(); for u in "${all[@]}"; do case $u in libsystem_malloc | libdispatch | libsystem_notify) ;; *) rest+=("$u") ;; esac; done

nightly; take new libsystem_malloc; trace t-malloc
nightly; take new libsystem_notify; trace t-notify
overlay; trace t-full
nightly; take new "${rest[@]}"; verdict v-rest
nightly; take new "${rest[@]}" libsystem_malloc; verdict v-rest-malloc
nightly; take new "${rest[@]}" libsystem_malloc libdispatch; verdict v-rest-malloc-dispatch; trace t-rest-malloc-dispatch
nightly; take new "${rest[@]}" libsystem_notify; verdict v-rest-notify; trace t-rest-notify
cat "$logs/verdicts.txt"
