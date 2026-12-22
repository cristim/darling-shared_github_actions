#!/usr/bin/env bash
# Proves the package dependencies of the gbm and OpenCL markers with the release's own tools.
set -euo pipefail
d=$1; t=$(mktemp -d); name=$(. /etc/os-release; echo "$PRETTY_NAME")
git clone -q --depth 1 https://github.com/darlinghq/cctools-port.git "$t/cctools"
b="$t/w/debbuild/src/buildtools"; mkdir -p "$b" "$t/w/debian/tmp" "$t/w/tools"
clang -w -I"$t/cctools/cctools/include" "$d/src/buildtools/elfdep.c" -o "$b/elfdep"
obj() { clang -target arm64-apple-macos11 -ffreestanding -c "$1" -o "$2"; }
marker() { mkdir -p "$t/w/debian/tmp/$1"; grep '__TEXT,__elfoptional' "$d/$2" > "$t/$1.c"; [ "$(wc -l < "$t/$1.c")" = 1 ]; obj "$t/$1.c" "$t/w/debian/tmp/$1/m.o"; "$b/elfdep" --classify "$t/w/debian/tmp/$1/m.o"; }
marker iosurface src/frameworks/IOSurface/src/gpubuffer.c
marker gui src/frameworks/OpenCL/src/OpenCLHost.c
# a required library next to the optional one: it must stay a requirement
echo '__attribute__((used, section("__TEXT,__elfname"))) static const char n[] = "libEGL.so.1";' > "$t/r.c"; obj "$t/r.c" "$t/w/debian/tmp/gui/r.o"
cd "$t/w"
if command -v dpkg-shlibdeps; then
  # only what the control file names, without the other build dependencies that pull these in
  grep -q 'libgbm1, ocl-icd-libopencl1' "$d/debian/control"
  ln -s "$d/tools/debian" tools/debian
  printf 'Source: x\n\nPackage: darling-gui\nArchitecture: any\nDescription: x\n\nPackage: darling-iosurface\nArchitecture: any\nDescription: x\n' > debian/control
  for p in iosurface gui; do tools/debian/make-shlibdeps $p; echo "RESULT $name $p: $(tr '\n' '|' < debian/darling-$p.substvars)"; done
  grep -q '^machoOptional:Depends=.*libgbm1' debian/darling-iosurface.substvars
  grep -q '^machoOptional:Depends=.*libopencl' debian/darling-gui.substvars
  grep -q '^macho:Depends=.*libegl1' debian/darling-gui.substvars
  if grep -h '^macho:Depends=' debian/*.substvars | grep -E 'gbm|opencl'; then echo 'FAIL: optional library required'; exit 1; fi
else
  req() { printf '%s\n' "$t"/w/debian/tmp/*/*.o | sh "$d/tools/rpm/darling-deps.req" "$1" "$b/elfdep" | sort; }
  echo "RESULT $name requires: $(req requires | tr '\n' ' ')| recommends: $(req recommends | tr '\n' ' ')"
  [ "$(req requires)" = 'libEGL.so.1()(64bit)' ]
  for l in libgbm.so.1 libOpenCL.so.1; do req recommends | grep -qxF "$l()(64bit)"; p=$(dnf -q repoquery --whatprovides "$l()(64bit)"); [ -n "$p" ]; echo "$l: $p"; done
  (cd "$d" && python3 tests/rpm-packaging.py)
fi
echo "PASS $name"
