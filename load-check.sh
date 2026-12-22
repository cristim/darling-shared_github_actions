#!/usr/bin/env bash
# usage, as root after nightly-check.sh in the same container: load-check.sh <names file>
set -euo pipefail
s=0
while read -r kind so; do ldconfig -p | grep -q "^[[:space:]]*$so " && echo "present: $kind $so" || { echo "MISSING on the host: $kind $so"; s=1; }; done < "$1"
cat > /tmp/load.py <<'P'
import ctypes
for lib, fn in (("avcodec", "avcodec_version"), ("avformat", "avformat_version"), ("avutil", "avutil_version"), ("swresample", "swresample_version"), ("swscale", "swscale_version")):
    f = getattr(ctypes.CDLL("/usr/lib/native/lib%s.dylib" % lib), fn)
    f.restype = ctypes.c_uint
    v = f()
    print("GUEST %s %d.%d.%d" % (lib, v >> 16, (v >> 8) & 255, v & 255))
P
cp /tmp/load.py /home/tester/load.py; chown tester /home/tester/load.py
su tester -c 'DPREFIX=/prefix/p timeout 300 darling shell /usr/bin/python2.7 /Volumes/SystemRoot/home/tester/load.py' 2>&1 | tee load.log
[ "$(grep -c '^GUEST' load.log)" = 5 ] || s=1
while read -r lib major; do grep -q "^GUEST ${lib#lib} $major\." load.log || { echo "WRONG version in the guest: $lib, expected $major"; s=1; }; done < <(sed -nE 's/^[a-z]+ (lib(av|sw)[a-z]+)\.so\.([0-9]+)$/\1 \3/p' "$1")
su tester -c 'DPREFIX=/prefix/p timeout 60 darling shutdown'
exit $s
