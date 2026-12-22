#!/usr/bin/env bash
# usage: swap.sh fetch|apply <distro>
# Puts another distribution's FFmpeg and libjpeg development files where this machine's own are, so that an
# incremental build of the Mach-O part links and compiles against them, and nothing can still find the old ones.
set -euo pipefail
inc=/usr/include/x86_64-linux-gnu lib=/usr/lib/x86_64-linux-gnu
av=(libavcodec libavformat libavutil libswresample libswscale)
d=$(dirname "$PWD")/swap/$2
case $1 in
fetch)
	mkdir -p "$d"
	if [ "$2" = ubuntu ]; then
		collect() { bash -c "$1"; }
	else
		case $2 in
			debian13) image=debian:13 install='apt-get update -q && apt-get install -yq --no-install-recommends libavcodec-dev libavformat-dev libavutil-dev libswresample-dev libswscale-dev libjpeg62-turbo-dev' ;;
			fedora45) image=fedora:45 install='dnf install -yq findutils libavcodec-free-devel libavformat-free-devel libavutil-free-devel libswresample-free-devel libswscale-free-devel libjpeg-turbo-devel' ;;
			arch) image=archlinux:latest install='pacman -Syu --noconfirm --needed ffmpeg libjpeg-turbo' ;;
		esac
		collect() { docker run --rm -v "$d:/out" "$image" bash -c "set -e; { $install; } >/dev/null; $1"; }
	fi
	out=/out; [ "$2" = ubuntu ] && out=$d
	collect "set -e; mkdir -p $out/av $out/jpeg $out/lib
		for h in ${av[*]}; do cp -rL \$(find /usr/include -type d -name \$h | head -1) $out/av/; done
		cp -L \$(find /usr/include -maxdepth 2 -name 'jpeglib.h' -o -maxdepth 2 -name 'jmorecfg.h' -o -maxdepth 2 -name 'jerror.h' -o -maxdepth 2 -name 'jconfig*.h') $out/jpeg/
		for l in ${av[*]} libjpeg; do cp -L \$(find /usr/lib /usr/lib64 -name \$l.so | head -1) $out/lib/; done
		chmod -R a+rX $out"
	for l in "$d"/lib/*.so; do echo "$2 $(basename "$l") $(readelf -d "$l" | sed -n 's/.*SONAME.*\[\(.*\)\]/\1/p')"; done | tee "$d/sonames"
	[ "$(wc -l < "$d/sonames")" = 6 ] ;;
apply)
	for h in "${av[@]}"; do sudo rm -rf "$inc/$h" "/usr/include/$h"; sudo cp -r "$d/av/$h" "$inc/"; done
	sudo find /usr/include "$inc" -maxdepth 1 \( -name jpeglib.h -o -name jmorecfg.h -o -name jerror.h -o -name 'jconfig*.h' \) -delete
	sudo cp "$d"/jpeg/*.h "$inc/"
	for l in "$d"/lib/*.so; do sudo rm -f "$lib/$(basename "$l")"; sudo cp "$l" "$lib/"; done
	# the wrapper rules do not depend on the host library, so remove what they generated
	for l in avcodec avformat avutil swresample swscale jpeg; do
		find debbuild/src -name "$l.c" -path "*/$([ $l = jpeg ] && echo native || echo CoreAudio)/$l.c" -print -delete
	done ;;
esac
