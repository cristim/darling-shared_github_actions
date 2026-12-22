#!/usr/bin/env bash
# usage: rebuild.sh, in the source directory after the full build
set -euo pipefail
bash ../../ci/trees.sh base
fail=
# ubuntu again at the end: the control, which should give back the files of the full build
for d in fedora45 arch debian13 ubuntu; do
  s=$SECONDS
  bash ../../ci/swap.sh apply $d
  case $d in debian13) l=19 ;; *) l=21 ;; esac
  cmake -DLLVM_DIR=/usr/lib/llvm-$l/lib/cmake/llvm debbuild > ../cmake-$d.log
  make -f debian/rules override_dh_auto_build-indep > ../build-$d.log 2>&1 || { tail -60 ../build-$d.log; grep -n 'error:' ../build-$d.log | head -20; fail="$fail $d"; continue; }
  bash ../../ci/trees.sh $d || fail="$fail $d"
  echo "TIME $d $((SECONDS - s)) s, $(grep -c 'Building' ../build-$d.log) objects"
done
[ -z "$fail" ] || { echo "FAILED:$fail"; exit 1; }
