#!/usr/bin/env bash
# usage, on an ubuntu runner: build.sh <out> <darling source> <tests> <darling-skills>
# Writes into <out>: overlay.tar (the requested directories, built), sonames (host libraries the guest
# loads) and t/<cpu>/<nn> (the test programs).
set -euo pipefail
here=$(dirname "$(realpath "$0")")
out=$(realpath "$1") src=$(realpath "$2") tests=$(realpath "$3")
guest_cc=$(realpath "$4")/darling-guest-testing/scripts/guest-cc.sh
build=$src/debbuild root=/opt/darling/libexec/darling
work=$(mktemp -d)

die() { echo "guest-test: $*" >&2; exit 1; }
# without the runner's CMake in /usr/local/bin and its compiler settings
clean() { env -i HOME="$HOME" CI=true PERL_USE_UNSAFE_INC=1 PATH=/usr/sbin:/usr/bin:/sbin:/bin "$@"; }
failed() { # <log>
	grep -nE 'error:|\*\*\*' "$1" | tail -30 || :
	tail -25 "$1"
	die "failed, see logs/${1##*/}"
}
logged() { # <name> <command>...
	local log=$out/logs/$1.log
	shift
	"$@" > "$log" 2>&1 || failed "$log"
}
# Some CMakeLists link a library without declaring the dependency, which only a full build hides. ld64
# names the file it lacks in the build tree: build the directory that makes it, then try again.
build_dir() { # <log name> <directory in the build tree> [depth]
	local depth=${3:-0} round=0 log missing previous='' paths path dir i
	while log=$out/logs/make-$1-$round.log; ! clean make -C "$build/$2" -j"$(nproc)" > "$log" 2>&1; do
		missing=$(sed -n "s#.*ignoring -dylib_file option, file not found: $build/\([^ ]*\).*#\1#p" "$log" | sort -u)
		# the warning alone also comes with links that succeed
		grep -q 'ld: file not found: ' "$log" && [[ -n $missing && $missing != "$previous" ]] && ((round < 8)) || failed "$log"
		((depth < 6)) || die "missing libraries nest too deep, probably a cycle, at $2: see logs/${log##*/}"
		previous=$missing
		round=$((round + 1))
		mapfile -t paths <<< "$missing"
		for i in "${!paths[@]}"; do
			path=${paths[i]} dir=${paths[i]}
			while [[ $dir == */* ]]; do
				dir=${dir%/*}
				[[ ! -f $build/$dir/Makefile ]] || break
			done
			# these build nearly everything
			case $dir in src | src/external | src/frameworks | src/private-frameworks) dir=none ;; esac
			[[ -f $build/$dir/Makefile ]] || die "no directory of its own builds $path"
			echo "make-$1 round $round: $2 lacks $path, building $dir"
			build_dir "$1.$round.$i" "$dir" $((depth + 1))
		done
	done
}

mkdir -p "$out/logs"
sudo rm -rf /usr/share/dotnet /usr/local/lib/android /opt/ghc /opt/hostedtoolcache
logged apt-update sudo apt-get update -q
logged apt-install sudo apt-get install -yq devscripts equivs debhelper ccache
(cd "$src" && logged build-deps sudo mk-build-deps -i -r -t "apt-get --no-install-recommends -yq" debian/control)
# CMake finds ccache by itself; a system-wide file because clean() drops the environment
printf '%s\n' "cache_dir = $HOME/.ccache" 'max_size = 3G' 'compiler_check = content' \
	'sloppiness = time_macros,include_file_mtime,include_file_ctime' | sudo tee /etc/ccache.conf
ccache --zero-stats
trap 'ccache --show-stats' EXIT
sudo bash "$here/prepare.sh" fetch "$out" macho

# the options of debian/rules, at the nightly's prefix
logged configure clean cmake -S "$src" -B "$build" -DCMAKE_INSTALL_PREFIX=/opt/darling -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	-DDEBIAN_PACKAGING=ON -DCMAKE_INSTALL_MESSAGE=NEVER -DCOMPONENTS=stock,jsc,cli_extra,cli_dev_gui_stubs \
	-DCMAKE_BUILD_TYPE=RelWithDebInfo -DDARLING_SWIFT_WMO=ON '-DDARLING_ARCHS=i386;x86_64;arm64' -DNO_DSYM=ON
# the linker's target is named after the triple; guest-cc.sh looks for *-apple-darwin*-ld
ld=$(clean make -C "$build" help | sed -n 's/^\.\.\. \([^ ]*-apple-darwin[0-9]*-ld\)$/\1/p')
[[ -n $ld ]] || die "the build tree has no linker target"
logged tools clean make -C "$build" -j"$(nproc)" "$ld" adhoc-sign elfdep clang_rt_osx

if [[ -s $out/build ]]; then
	n=0
	mkdir "$work/overlay"
	while read -r dir <&3; do
		n=$((n + 1))
		[[ -f $build/$dir/Makefile ]] || die "$dir has no Makefile in the build tree"
		build_dir "$n" "$dir"
		logged "install-$n" clean DESTDIR="$work/stage$n" cmake --install "$build/$dir"
		[[ -d $work/stage$n && -n $(find "$work/stage$n" ! -type d -print -quit) ]] || die "$dir installs nothing"
		cp -a "$work/stage$n/." "$work/overlay/"
	done 3< "$out/build"

	outside=$(cd "$work/overlay" && find . -mindepth 1 ! -path ./opt ! -path ./opt/darling ! -path './opt/darling/*')
	[[ -z $outside ]] || die "installed outside /opt/darling: $outside"
	find "$work/overlay" ! -type d -printf '%P\n' | sort > "$work/files"
	while IFS= read -r file <&3; do
		new=$work/overlay/$file old=/$file
		if [[ -L $new ]]; then
			sum="-> $(readlink "$new")"
			if [[ -L $old && $(readlink "$old") == "$(readlink "$new")" ]]; then state=same; else state=changed; fi
		else
			[[ $(head -c4 "$new" | od -An -tx1 | tr -d ' ') != 7f454c46 ]] || die "$file is a Linux binary: only the guest's part can be replaced"
			sum=$(sha256sum < "$new"); sum=${sum%% *}
			if sudo cmp -s "$new" "$old"; then state=same; else state=changed; fi
		fi
		[[ -e $old || -L $old ]] || state=new
		echo "$state $sum /$file"
	done 3< "$work/files" | tee "$out/logs/overlay.txt"

	tar -C "$work/overlay" --owner=0 --group=0 -cf "$out/overlay.tar" opt
	sudo tar -xf "$out/overlay.tar" -C / --keep-directory-symlink --no-overwrite-dir
fi

# elfdep fails on files that are not Mach-O
sudo find "$root" -type f -exec sh -c 'for f; do "$0" --classify "$f" 2>/dev/null || :; done' "$build/src/buildtools/elfdep" {} + |
	{ grep -E '^(required|optional) ' || :; } > "$work/sonames"
# libiridium loads LLVM by a name no section declares
{ sudo grep -aohE 'libLLVM(-[0-9]+\.so|\.so\.[0-9]+\.[0-9]+)' "$root/usr/lib/darling/libiridium.dylib" || :; } |
	sed 's/^/optional /' >> "$work/sonames"
sort -u "$work/sonames" > "$out/sonames"
[[ -s $out/sonames ]] || die "found no host library names"

while read -r cpu <&3; do
	mkdir -p "$out/t/$cpu"
	n=0
	while read -r _ path _ <&4; do
		n=$((n + 1))
		bin=$out/t/$cpu/$(printf %02d "$n")
		# under another name until it is complete: a test without its file counts as not compiled
		case $path in
		*.c | *.m)
			# from the source root: some CFLAGS name sources and include directories relative to it
			if cflags=$(sed -n 's|^// CFLAGS:||p' "$src/$path" 2> "$bin.log" | tr '\r\n' '  ') &&
				read -ra flags <<< "$cflags" &&
				(cd "$src" && DARLING_SRC=$src DARLING_BUILD=$build DARLING_ROOT=$root \
					"$guest_cc" -a "$cpu" -o "$bin.part" "$path" ${flags[@]+"${flags[@]}"}) > "$bin.log" 2>&1 < /dev/null; then
				mv "$bin.part" "$bin"
			fi ;;
		*) if cp "$src/$path" "$bin.part" 2> "$bin.log"; then mv "$bin.part" "$bin"; fi ;;
		esac
		[[ -f $bin ]] || { echo "not compiled for $cpu: $path"; cat "$bin.log"; }
	done 4< "$tests"
done 3< "$out/cpu"
