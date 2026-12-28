#!/usr/bin/env bash
# sd.sh ARCH: runs the SwiftData overlay's tests in the guest
set -uo pipefail
a=$1; D=/work/art/$a; bad=0; ls $D; chmod -R a+rX /work; chmod a+rx $D/*
g() { timeout -k 10 $1 runuser -u tester -- env DPREFIX=/prefix/plain PATH="$PATH:/opt/darling/bin" darling "${@:2}" < /dev/null; }
g 300 shell true || { echo "Darling did not start"; exit 1; }
for t in $D/swiftdata*; do n=${t##*/}
  g 120 shell /usr/bin/env DYLD_PRINT_LIBRARIES=1 /Volumes/SystemRoot$t > /tmp/$n.log 2>&1; r=$?
  own=$(grep -ac 'work/art/.*SwiftDataTesting' /tmp/$n.log); p=$(grep -ac '^ok:' /tmp/$n.log); f=$(grep -ac '^FAIL' /tmp/$n.log)
  k=$(grep -ac '^SKIP' /tmp/$n.log); echo "RESULT $a $n rc=$r ok=$p FAIL=$f SKIP=$k own library=$own"; grep -a '^SKIP' /tmp/$n.log
  [ $r = 0 ] && [ $f = 0 ] && [ $p -ge 1 ] && [ $own -ge 1 ] || { bad=1; grep -av 'dyld.*loaded\|^ok:' /tmp/$n.log | tail -12; }
done
g 60 shutdown; exit $bad
