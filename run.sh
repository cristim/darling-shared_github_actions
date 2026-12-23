#!/usr/bin/env bash
# usage, as root in a clean ubuntu:26.04 --privileged container, with /prefix on a real file system:
#   run.sh setup <build>                          install the nightly and its host libraries
#   run.sh all <build> <tests> <logs>             run the arms; fails unless all but the before arm pass
set -euo pipefail
here=$(dirname "$(realpath "$0")")
ulimit -c 0
xvfb_pid=''
use_display=''

die() { echo "guest-test: $*" >&2; exit 1; }
cpu() { local m; m=$(uname -m); echo "${m/aarch64/arm64}"; }

stop_xvfb() {
	local i
	if [[ -n ${xvfb_pid:-} ]]; then
		kill "$xvfb_pid" 2>/dev/null || :
		for i in $(seq 1 20); do
			kill -0 "$xvfb_pid" 2>/dev/null || break
			sleep 0.1
		done
		kill -KILL "$xvfb_pid" 2>/dev/null || :
		wait "$xvfb_pid" 2>/dev/null || :
		xvfb_pid=''
	fi
}

setup() {
	export DEBIAN_FRONTEND=noninteractive
	local pkgs=(ca-certificates curl xz-utils procps xdg-user-dirs libstdc++6 \
		libegl1 libgl1 libglu1-mesa libx11-6 libxcursor1 libxext6 libxi6 libxrandr2 libxkbfile1 libxkbcommon0 \
		libwayland-client0 libwayland-cursor0 libcairo2 libfontconfig1 libfreetype6 libgif7 libjpeg-turbo8 \
		libpng16-16t64 libtiff6 libpulse0 libavcodec62 libavformat62 libavutil60 libswresample6 libswscale9 \
		libdbus-1-3 libfuse2t64 fuse3 libvulkan1 libllvm21 libgbm1 ocl-icd-libopencl1)
	if [[ -s $1/display ]]; then pkgs+=(xvfb); fi
	apt-get update -q
	apt-get install -yq --no-install-recommends "${pkgs[@]}" > /dev/null
	bash "$here/prepare.sh" fetch "$1" macho "host-$(cpu)"

	# a library that is missing must not look like a Darling failure
	local so missing='' unresolved
	while read -r _ so <&3; do
		[[ -e /usr/lib/$(uname -m)-linux-gnu/$so || -e /usr/lib/$so || -e /opt/darling/libexec/darling/lib/$so ]] || missing+=" $so"
	done 3< "$1/sonames"
	[[ -z $missing ]] || die "host libraries missing:$missing"
	unresolved=$(ldd /opt/darling/bin/darling /opt/darling/bin/darlingserver /opt/darling/libexec/darling/usr/libexec/darling/mldr)
	[[ $unresolved != *"not found"* ]] || die "host programs do not resolve: $unresolved"

	useradd -m tester
	chown tester /prefix
}

guest() { # <seconds> <darling arguments>...
	local seconds=$1
	local -a extra_env=()
	shift
	if [[ -n ${use_display:-} ]]; then
		extra_env=(-u WAYLAND_DISPLAY DISPLAY=:200 DARLING_APPKIT_BACKEND=x11)
	fi
	timeout -k 10 "$seconds" runuser -u tester -- env ${extra_env[@]+"${extra_env[@]}"} DPREFIX="/prefix/$arm" PATH="$PATH:/opt/darling/bin" darling "$@" < /dev/null
}

boot() {
	guest 300 shell true >> "$logs/$arm/00-boot.log" 2>&1 && return
	echo "guest-test: Darling did not start ($arm)"
	booted=
}

stop() {
	guest 60 shutdown >> "$logs/$arm/00-boot.log" 2>&1 || :
	pkill -KILL -u tester || :
}

run_arm() { # <arm> <build> <tests> <logs>
	arm=$1 logs=$4
	local build=$2 seconds path rest args n=0 nn name bin log rc start took status command booted=1
	mkdir -p "$logs/$arm"
	boot || :
	while read -r seconds path rest <&3; do
		n=$((n + 1))
		nn=$(printf %02d "$n")
		name=${path##*/}; name=${name%.*}
		bin=$build/t/$(cpu)/$nn log=$logs/$arm/$nn-$name.log
		took=0
		if [[ -z $booted ]]; then
			status=not-booted
		elif [[ ! -f $bin ]]; then
			status=not-compiled
			cp "$bin.log" "$log" 2>/dev/null || :
		else
			case $path in
			*.sh) command=(sh "/Volumes/SystemRoot$bin") ;;
			*.py) command=(python2.7 "/Volumes/SystemRoot$bin") ;;
			*) command=("/Volumes/SystemRoot$bin") ;;
			esac
			read -ra args <<< "$rest"
			rc=0 start=$SECONDS
			# into a file, never a pipe: what is left running keeps a pipe open
			guest "$seconds" shell "${command[@]}" ${args[@]+"${args[@]}"} > "$log" 2>&1 || rc=$?
			took=$((SECONDS - start))
			if ((rc == 0)); then
				status=pass
			elif ((rc == 124 || rc == 137)) && ((took >= seconds)); then
				status=timeout
				stop
				boot || :
			else
				status="fail $rc"
			fi
		fi
		printf '%s\t%s\t%s\t%s\t%s\n' "$arm" "$nn" "$name" "$took" "$status" | tee -a "$logs/results.tsv"
	done 3< "$3"
	stop
}

report() { # <build> <logs>
	{
		echo "### guest tests, $(cpu)"
		sed 's/^/- /' "$1/shas"
		echo
		echo '| arm | # | test | seconds | status | note |'
		echo '|---|---|---|---|---|---|'
		awk -F '\t' '
			$1 == "before" { before[$2] = $5 }
			$1 != "before" { ran = 1; if ($5 != "pass") bad = 1 }
			{ note = $1 == "after" && $5 == "pass" && before[$2] == "pass" ? "also passes without the change" : ""
			  printf "| %s | %s | %s | %s | %s | %s |\n", $1, $2, $3, $4, $5, note }
			END { exit bad || !ran }' "$2/results.tsv"
	} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
}

all() {
	local build tests logs work=/work arms=(plain) each
	build=$(realpath "$1") tests=$(realpath "$2")
	mkdir -p "$3" "$work"
	logs=$(realpath "$3")
	cp "$build/shas" "$logs/"
	# where tester can read; artifacts lose the execute bit
	cp -R "$build/t" "$work/"
	chmod -R a+rx "$work"
	[[ ! -f $build/overlay.tar ]] || arms=(before after)
	use_display=''
	xvfb_pid=''
	if [[ -s $build/display ]]; then
		use_display=1
		local x11_sock=${X11_SOCK:-/tmp/.X11-unix/X200} wait_i
		[[ ! -e $x11_sock && ! -L $x11_sock ]] || die "display socket already exists: $x11_sock"
		trap stop_xvfb EXIT
		trap 'exit 130' INT
		trap 'exit 143' TERM
		Xvfb :200 -screen 0 1280x800x24 -ac -noreset -nolisten tcp > "$logs/xvfb.log" 2>&1 &
		xvfb_pid=$!
		for wait_i in $(seq 1 50); do
			[[ -S $x11_sock ]] && break
			kill -0 "$xvfb_pid" 2>/dev/null || die "Xvfb exited early (see xvfb.log)"
			sleep 0.1
		done
		[[ -S $x11_sock ]] || die "Xvfb did not create $x11_sock (see xvfb.log)"
	fi
	for each in "${arms[@]}"; do
		[[ $each != after ]] || tar -xf "$build/overlay.tar" -C / --keep-directory-symlink --no-overwrite-dir
		# a fresh working directory, so that one arm's files cannot reach the other
		mkdir "$work/$each"
		chown tester "$work/$each"
		cd "$work/$each"
		run_arm "$each" "$work" "$tests" "$logs"
	done
	stop_xvfb
	trap - EXIT INT TERM
	report "$build" "$logs"
}

case ${1:-} in
setup) setup "$2" ;;
all) all "${@:2}" ;;
*) die "unknown command: ${1:-}" ;;
esac
