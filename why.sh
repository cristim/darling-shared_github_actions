#!/usr/bin/env bash
# usage: why.sh, in the source directory: finds which step makes finished objects out of date
set -euo pipefail
t="bsdln getuuid adhoc-sign"
snap() { rm -rf ../snap-$1; mkdir ../snap-$1; (cd debbuild && find . \( -name flags.make -o -name build.make -o -name 'compiler_depend.*' -o -name CMakeCache.txt -o -name '*.rsp' \) -print0 | xargs -0 stat -c '%y %n' | sort -k4 > ../../snap-$1/times; find . \( -name flags.make -o -name CMakeCache.txt \) -print0 | sort -z | xargs -0 sha256sum > ../../snap-$1/sums; cp CMakeCache.txt ../../snap-$1/; cp src/bsdln/CMakeFiles/bsdln.dir/flags.make ../../snap-$1/); }
build() { # <name>
	echo "=== $1: what make does and why"
	(cd debbuild && CFLAGS="" CXXFLAGS="" OBJCFLAGS="" OBJCXXFLAGS="" CPPFLAGS="" LDFLAGS="" make --debug=b $t > ../../make-$1.log 2>&1) || { tail -30 ../make-$1.log; exit 1; }
	echo "objects built: $(grep -c 'Building' ../make-$1.log || true)"
	grep -E 'is newer than target' ../make-$1.log | sed 's/^ *//' | sort | uniq -c | sort -rn | head -12 || true
}
compare() { # <a> <b>
	echo "=== changed between $1 and $2: flags.make and CMakeCache.txt"
	diff ../snap-$1/sums ../snap-$2/sums | grep -c '^>' || true; diff ../snap-$1/CMakeCache.txt ../snap-$2/CMakeCache.txt | head -20 || true
	diff ../snap-$1/flags.make ../snap-$2/flags.make | cut -c1-600 || true
	echo "rewritten files by name:"; diff ../snap-$1/times ../snap-$2/times | { grep '^>' || true; } | sed 's/.*\///' | sort | uniq -c || true
}
rm -f debian/changelog; dch -u low -v 0.1.1 --create --distribution unstable --package darling x < /dev/null
time dpkg-buildflags > /dev/null
make -f debian/rules override_dh_auto_configure-indep > ../configure.log 2>&1 || { tail -40 ../configure.log; exit 1; }
snap configured; build first; build again
snap a; cmake debbuild > ../c1.log 2>&1; snap b; compare a b; build after-cmake
bash ../../ci/swap.sh apply fedora45; build after-swap
snap c; cmake -DLLVM_DIR=/usr/lib/llvm-21/lib/cmake/llvm debbuild > ../c2.log 2>&1; snap d; compare c d; build after-cmake-llvm
snap e; cmake -DLLVM_DIR=/usr/lib/llvm-19/lib/cmake/llvm debbuild > ../c3.log 2>&1; snap f; compare e f; build after-cmake-llvm19
# the same through debian/rules, as the real rebuild does it; only long enough to see the host tools
echo "=== debian/rules"
MAKEFLAGS=--debug=b timeout 240 make -f debian/rules override_dh_auto_build-indep > ../rules.log 2>&1 || true
grep -E 'is newer than target' ../rules.log | sed 's/^ *//' | grep -E 'bsdln|getuuid|adhoc-sign' | sort | uniq -c | head -20 || true
grep -nE 'Building .*(bsdln|getuuid|adhoc-sign)' ../rules.log | head || true
grep -nE '^(cd|make|cmake|dh_)|cmake ' ../rules.log | cut -c1-300 | head -15 || true
