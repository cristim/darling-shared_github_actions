#!/usr/bin/env bash
# usage: repack.sh trees|deps|compare|boot ...
set -euo pipefail
deps() { # <dir of debs>: one line per package and field, in a fixed order
	for d in "$1"/*.deb; do
		p=$(dpkg-deb -f "$d" Package); [[ $p == *-dbgsym ]] && continue
		for f in Depends Recommends; do echo "$p $f: $(dpkg-deb -f "$d" $f | sed 's/, /\n/g' | sed -E 's/ \(= [^)]*\)//' | sort | paste -sd, )"; done
		dpkg-deb --fsys-tarfile "$d" | tar -tv | awk -v p="$p" '{ print p, $1, $6 }' | grep -v '/usr/share/doc/' >> "$2.files"
	done | sort > "$2.deps"
	sort -o "$2.files" "$2.files"
}
case $1 in
trees) # <debs> <out>: one tree per install component, as the build stages them
	while read -r suffix component; do
		mkdir -p "$3/$component"
		deb=$(ls "$2"/darling-"$suffix"_*.deb); [ "$(echo "$deb" | wc -l)" = 1 ]
		dpkg-deb --fsys-tarfile "$deb" | tar -xpC "$3/$component"
		rm -rf "$3/$component/usr/share/doc" "$3/$component/usr/lib/darling/shutdown-user.sh" "$3/$component/usr/share/lintian"
	done <<-M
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
		core-native core_native
	M
	stat -c '%A %U %n' "$3/core_native/usr/bin/darling" ;;
deps) deps "$2" "$3" ;;
compare) # <original> <repacked>
	s=0; for x in deps files; do echo "== $x: $(wc -l < "$2.$x") and $(wc -l < "$3.$x") lines"; diff "$2.$x" "$3.$x" > "$3.$x.diff" || { s=1; head -40 "$3.$x.diff"; }; done
	grep -c 'libavcodec' "$3.deps"; exit $s ;;
boot) # as an ordinary user, with the prefix on a real file system
	id tester 2>/dev/null || useradd -m tester; mkdir -p /prefix; chown tester /prefix
	for i in 1 2; do echo "-- start $i"; time su tester -c 'DPREFIX=/prefix/p timeout 300 darling shell sh -c "sw_vers; uname -a; echo BOOTED"' 2>&1 | tee "boot$i.log" | tail -40; done
	su tester -c 'DPREFIX=/prefix/p timeout 60 darling shutdown' || true
	grep -q '^BOOTED' boot1.log && grep -q '^BOOTED' boot2.log ;;
esac
