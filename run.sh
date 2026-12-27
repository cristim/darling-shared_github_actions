#!/usr/bin/env bash
# usage, as root in a clean ubuntu:26.04 --privileged container, with /prefix on a real file system:
#   run.sh setup <build>                          install the nightly and its host libraries
#   run.sh all <build> <tests> <logs>             run the arms; fails unless all but the before arm pass
set -euo pipefail
here=$(dirname "$(realpath "$0")")
ulimit -c 0
xvfb_pid=''
use_display=''
nat_src=''
nat_build=''
nat_stage=''

die() { echo "guest-test: $*" >&2; exit 1; }
cpu() { local m; m=$(uname -m); echo "${m/aarch64/arm64}"; }

cleanup_native() {
	local d
	for d in "${nat_src:-}" "${nat_build:-}" "${nat_stage:-}"; do
		[[ -n $d ]] && rm -rf "$d"
	done
	nat_src='' nat_build='' nat_stage=''
}

nat_logged() { # <logpath> <command>...
	local log=$1
	shift
	if ! "$@" >> "$log" 2>&1; then
		grep -nE 'error:|\*\*\*' "$log" | tail -30 || :
		tail -25 "$log"
		die "native build failed, see logs/${log##*/}"
	fi
}

build_native() { # <build> <logs>
	local build logs dir n=0 machine outside file new old sum state unresolved hdr
	build=$(realpath "$1")
	mkdir -p "$2"
	logs=$(realpath "$2")
	[[ -s $build/native ]] || return 0

	case $(uname -m) in
	x86_64) machine=X86-64 ;;
	aarch64) machine=AArch64 ;;
	*) die "unsupported CPU: $(uname -m)" ;;
	esac

	export DEBIAN_FRONTEND=noninteractive
	export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*'
	trap cleanup_native EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	nat_src=$(mktemp -d)
	nat_build=$(mktemp -d)
	nat_stage=$(mktemp -d)

	: > "$logs/native-apt.log"
	nat_logged "$logs/native-apt.log" apt-get update -q
	nat_logged "$logs/native-apt.log" apt-get install -yq --no-install-recommends git build-essential file ca-certificates
	nat_logged "$logs/native-source.log" bash "$here/prepare.sh" source "$build" "$nat_src" --native
	nat_logged "$logs/native-deps.log" apt-get build-dep -yq --no-install-recommends "$nat_src"
	nat_logged "$logs/native-configure.log" env -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS \
		cmake -S "$nat_src" -B "$nat_build" -DCMAKE_INSTALL_PREFIX=/opt/darling -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
		-DDEBIAN_PACKAGING=ON -DCMAKE_INSTALL_MESSAGE=NEVER -DCOMPONENTS=stock,jsc,cli_extra,cli_dev_gui_stubs \
		-DCMAKE_BUILD_TYPE=RelWithDebInfo -DDARLING_BUILD_MACHO=OFF -DDARLING_NO_CCACHE=ON

	mkdir -p "$nat_stage/overlay"
	while read -r dir <&3; do
		n=$((n + 1))
		[[ -f $nat_build/$dir/Makefile ]] || die "$dir has no Makefile in native build tree"
		nat_logged "$logs/native-make-$n.log" env -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS \
			make -C "$nat_build/$dir" -j"$(nproc)"
		nat_logged "$logs/native-install-$n.log" env -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS \
			DESTDIR="$nat_stage/part$n" cmake --install "$nat_build/$dir"
		[[ -d $nat_stage/part$n && -n $(find "$nat_stage/part$n" ! -type d -print -quit) ]] || die "$dir installs nothing"
		cp -a "$nat_stage/part$n/." "$nat_stage/overlay/"
	done 3< "$build/native"

	outside=$(cd "$nat_stage/overlay" && find . -mindepth 1 ! -path ./opt ! -path ./opt/darling ! -path './opt/darling/*')
	[[ -z $outside ]] || die "native build installed outside /opt/darling: $outside"
	find "$nat_stage/overlay" ! -type d -printf '%P\n' | sort > "$nat_stage/files"
	while IFS= read -r file <&3; do
		new=$nat_stage/overlay/$file old=/$file
		if [[ -L $new ]]; then
			sum="-> $(readlink "$new")"
			if [[ -L $old && $(readlink "$old") == "$(readlink "$new")" ]]; then state=same; else state=changed; fi
		else
			if [[ $(head -c4 "$new" | od -An -tx1 | tr -d ' ') == 7f454c46 ]]; then
				[[ $file == opt/darling/libexec/darling/lib/*.so || $file == opt/darling/libexec/darling/lib/*.so.[0-9]* || -x $new ]] || die "$file is not executable"
				hdr=$(LC_ALL=C readelf -h "$new") || die "readelf failed for $file"
				grep -q "Machine:.*$machine\$" <<< "$hdr" || die "$file is not built for $machine"
				unresolved=$(ldd "$new" 2>&1) || die "ldd failed for $file: $unresolved"
				[[ $unresolved != *"not found"* ]] || die "$file does not resolve: $unresolved"
			fi
			sum=$(sha256sum < "$new"); sum=${sum%% *}
			if [[ ! -L $old ]] && cmp -s "$new" "$old"; then state=same; else state=changed; fi
		fi
		[[ -e $old || -L $old ]] || state=new
		echo "$state $sum /$file"
	done 3< "$nat_stage/files" | tee "$logs/overlay-native.txt"

	# Pack only non-directory entries so extraction with --unlink-first replaces files without failing on directories
	(cd "$nat_stage/overlay" && find opt ! -type d -print0) | \
		tar -C "$nat_stage/overlay" --owner=0 --group=0 --null -T - -cf "$build/overlay-native.tar"
	cleanup_native
	trap - EXIT INT TERM
}

stop_xvfb() {
	local pid=${xvfb_pid:-} i
	[[ -n $pid ]] || return 0
	xvfb_pid=''
	kill "$pid" 2>/dev/null || :
	for i in $(seq 1 20); do
		kill -0 "$pid" 2>/dev/null || break
		sleep 0.1
	done
	if kill -0 "$pid" 2>/dev/null; then
		kill -KILL "$pid" 2>/dev/null || :
	fi
	wait "$pid" 2>/dev/null || :
}

setup() {
	export DEBIAN_FRONTEND=noninteractive
	local pkgs=(ca-certificates curl xz-utils procps xdg-user-dirs libstdc++6 \
		libegl1 libgl1 libglu1-mesa libx11-6 libxcursor1 libxext6 libxi6 libxrandr2 libxkbfile1 libxkbcommon0 \
		libwayland-client0 libwayland-cursor0 libcairo2 libfontconfig1 libfreetype6 libgif7 libjpeg-turbo8 \
		libpng16-16t64 libtiff6 libpulse0 libavcodec62 libavformat62 libavutil60 libswresample6 libswscale9 \
		libdbus-1-3 libfuse2t64 fuse3 libvulkan1 mesa-vulkan-drivers libllvm21 libgbm1 ocl-icd-libopencl1)
	if [[ -s $1/display ]]; then pkgs+=(xvfb sway wayland-utils); fi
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
		extra_env=(-u DISPLAY WAYLAND_DISPLAY=wayland-9 XDG_RUNTIME_DIR=/tmp/xrt DARLING_APPKIT_BACKEND=wayland WAYLAND_DEBUG=client)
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
	[[ ! -f $build/overlay.tar && ! -f $build/overlay-native.tar ]] || arms=(before after)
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
		useradd -m compositor # stop() kills the processes of tester
		install -d -o compositor -m 755 /tmp/xrt
		printf 'xwayland disable\noutput HEADLESS-1 resolution 1280x800\nfor_window [app_id=".*"] floating enable\n' > /tmp/sway.conf
		runuser -u compositor -- env XDG_RUNTIME_DIR=/tmp/xrt WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman sway -c /tmp/sway.conf > "$logs/wm.log" 2>&1 &
		( cd /tmp/xrt; for wait_i in $(seq 1 50); do [[ -S wayland-1 ]] && break; sleep 0.2; done; ln -sf wayland-1 wayland-9 )
		for wait_i in $(seq 1 50); do
			[[ -S /tmp/xrt/wayland-9 ]] && break
			sleep 0.2
		done
		chmod 777 /tmp/xrt /tmp/xrt/wayland-9
		runuser -u tester -- env XDG_RUNTIME_DIR=/tmp/xrt WAYLAND_DISPLAY=wayland-9 wayland-info 2>&1 | grep interface | cut -c1-90 | tee "$logs/wm.txt"
		grep -q xdg_wm_base "$logs/wm.txt" || die "no Wayland compositor"
	fi
	for each in "${arms[@]}"; do
		if [[ $each == after ]]; then
			[[ ! -f $build/overlay.tar ]] || tar -xf "$build/overlay.tar" -C / --keep-directory-symlink --no-overwrite-dir
			[[ ! -f $build/overlay-native.tar ]] || tar -xf "$build/overlay-native.tar" -C / --keep-directory-symlink --unlink-first
		fi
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
build-native) build_native "$2" "$3" ;;
all) all "${@:2}" ;;
*) die "unknown command: ${1:-}" ;;
esac
