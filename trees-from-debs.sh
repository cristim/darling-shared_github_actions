#!/usr/bin/env bash
# usage, as root: trees-from-debs.sh <debs of the full build> <changed files of a distribution> <out>: one tree per install component
set -euo pipefail
mkdir "$3" overlay; tar -C overlay --zstd -xpf "$2"
while read -r suffix component; do
	mkdir -p "$3/$component"
	deb=("$1"/darling-"$suffix"_*.deb); [ ${#deb[@]} = 1 ]
	dpkg-deb --fsys-tarfile "${deb[0]}" | tar -xpC "$3/$component"
	rm -rf "$3/$component/usr/share/doc" "$3/$component/usr/lib/darling/shutdown-user.sh" "$3/$component/usr/share/lintian"
	if [ -d "overlay/$suffix" ]; then cp -a "overlay/$suffix/." "$3/$component/"; rm -r "overlay/$suffix"; fi
done <<M
core core
system system
cli cli
ffi ffi
cli-devenv cli_dev
cli-gui-common cli_gui_common
iokitd iokitd
cli-devenv-gui-common cli_dev_gui_common
cli-extra cli_extra
gui gui
python2 python
cli-python2-common cli_python_common
pyobjc pyobjc
ruby ruby
perl perl
jsc jsc
iosurface iosurface
cli-devenv-gui-stubs-common cli_dev_gui_stubs_common
gui-stubs gui_stubs
M
[ -z "$(ls overlay)" ] || { echo "left over: $(ls overlay)"; exit 1; }
