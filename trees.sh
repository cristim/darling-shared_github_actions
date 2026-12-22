#!/usr/bin/env bash
# usage: trees.sh <distro>: install the build into ../trees/<distro>, list its files and the host libraries they name
set -euo pipefail
t=$PWD/../trees/$1; rm -rf debian/tmp
make -s -f debian/rules override_dh_auto_install-indep > /dev/null
mkdir -p ../trees; mv debian/tmp "$t"
(cd "$t" && find . -type f -print0 | sort -z | xargs -0 sha256sum) > "$t.sums"
find "$t" -type f -size +4k -print0 | xargs -0 -n1 -P4 debbuild/src/buildtools/elfdep --classify 2>/dev/null | sort -u > "$t.names" || true
echo "== $1: $(wc -l < "$t.sums") files, $(wc -l < "$t.names") host libraries"; cat "$t.names"
[ "$1" = base ] && exit 0
b=../trees/base
echo "== $1 against base: $(comm -13 <(sort $b.sums) <(sort "$t.sums") | wc -l) changed files"
comm -13 <(sort $b.sums) <(sort "$t.sums") | cut -c67- | tee "$t.changed" | head -80
diff $b.names "$t.names" || true
# every FFmpeg and libjpeg name must be this distribution's
s=0
while read -r _ _ so; do grep -q " $so\$" "$t.names" || { echo "FAIL: $so not used"; s=1; }; done < "../swap/$1/sonames"
while read -r so; do grep -q " $so\$" "../swap/$1/sonames" || { echo "FAIL: leftover $so"; s=1; }; done < <(grep -oE 'lib(av|sw|jpeg)[a-z]*\.so\.[0-9]+' "$t.names")
tar -C "$t" --zstd -cf "../out-$1.tar.zst" -T "$t.changed"
rm -rf "$t"
exit $s
