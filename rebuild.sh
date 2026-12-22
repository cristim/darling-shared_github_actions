#!/usr/bin/env bash
# usage: rebuild.sh, in the source directory after the full build
set -euo pipefail
# Which step makes finished objects out of date? One small tool per step, as building it makes it current again.
probe() { # <step> <target>
  (cd debbuild && CFLAGS="" CXXFLAGS="" OBJCFLAGS="" OBJCXXFLAGS="" CPPFLAGS="" LDFLAGS="" make --debug=b $2) > ../probe-$1.log 2>&1 || { echo "probe $1 failed"; tail -20 ../probe-$1.log; }
  echo "PROBE $1 ($2): $(grep -c 'Building' ../probe-$1.log || true) objects"
  grep -E "is newer than target|\.o' does not exist" ../probe-$1.log | sed 's/^ *//' | sort | uniq -c | sort -rn | head -12 || true
}
probe after-full-build bsdln
bash ../../ci/trees.sh base
probe after-install getuuid
fail= first=1
# ubuntu again at the end: the control, which should give back the files of the full build
for d in arch debian13 ubuntu; do
  s=$SECONDS
  bash ../../ci/swap.sh apply $d
  [ -z "$first" ] || probe after-swap adhoc-sign
  case $d in debian13) l=19 ;; *) l=21 ;; esac
  cmake -DLLVM_DIR=/usr/lib/llvm-$l/lib/cmake/llvm debbuild > ../cmake-$d.log
  [ -z "$first" ] || probe after-cmake iconset2icns
  first=
  MAKEFLAGS=--debug=b make -f debian/rules override_dh_auto_build-indep > ../build-$d.log 2>&1 || { tail -60 ../build-$d.log; grep -n 'error:' ../build-$d.log | head -20; fail="$fail $d"; continue; }
  echo "REASONS $d"; grep -aoE "Prerequisite '[^']*' is newer|[^/]*\.o' does not exist" ../build-$d.log | sort | uniq -c | sort -rn | head -25 || true
  bash ../../ci/trees.sh $d || fail="$fail $d"
  echo "TIME $d $((SECONDS - s)) s, $(grep -c 'Building' ../build-$d.log) objects"
done
[ -z "$fail" ] || { echo "FAILED:$fail"; exit 1; }
