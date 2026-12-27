#!/usr/bin/env bash
# ipk.sh ARCH: links the test objects against the built frameworks and runs them in the guest
set -uo pipefail
a=$1; X=/opt/darling/libexec/darling; F=/work/art/build/src/external/swift; [ -d $F ] || F=$(dirname "$(find /work/art -name 'InternalSwiftProtobuf.framework' | head -1)")
O=$(dirname "$(find /work/art -path "*/$a/internalSwiftProtobuf.o" | head -1)"); echo "frameworks $F, objects $O"; mkdir -p /work/lib /work/bin
for f in CollectionsInternal InternalSwiftProtobuf AsyncAlgorithmsInternal; do ln -s $F/$f.framework/Versions/A/$f /work/lib/libswift$f.dylib; ln -sfn Versions/A/$f $F/$f.framework/$f; done
ln -s $X/System/Library/Frameworks/Combine.framework/Versions/A/Combine /work/lib/libswiftCombine.dylib
ld=$(command -v ld64.lld || ls /usr/bin/ld64.lld* /usr/lib/llvm-*/bin/ld64.lld 2>/dev/null | head -1); bad=0
for t in collectionsInternal internalSwiftProtobuf asyncAlgorithmsInternal; do
  $ld -arch $a -platform_version macos 26.0 26.0 -syslibroot $X -L/work/lib -L$X/usr/lib/swift -L$X/usr/lib -F$X/System/Library/Frameworks -o /work/bin/$t $O/$t.o -lSystem -adhoc_codesign 2>&1 | grep error; done
chmod -R a+rX /work; chmod a+rx /work/bin/*
g() { timeout -k 10 $1 runuser -u tester -- env DPREFIX=/prefix/plain PATH="$PATH:/opt/darling/bin" darling "${@:2}" < /dev/null; }
g 300 shell true || { echo "Darling did not start"; exit 1; }
R=/Volumes/SystemRoot
for t in collectionsInternal internalSwiftProtobuf asyncAlgorithmsInternal; do
  g 120 shell /usr/bin/env DYLD_PRINT_LIBRARIES=1 DYLD_FRAMEWORK_PATH=$R$F $R/work/bin/$t > /tmp/$t.log 2>&1; r=$?
  own=$(grep -acE "work/art/.*Internal(SwiftProtobuf)?\.framework" /tmp/$t.log); p=$(grep -ac ^PASS /tmp/$t.log); f=$(grep -ac ^FAIL /tmp/$t.log)
  echo "RESULT $a $t rc=$r PASS=$p FAIL=$f own framework loads=$own"; [ $r = 0 ] && [ $p -ge 1 ] && [ $f = 0 ] && [ $own -ge 1 ] || { bad=1; grep -av 'dyld.*loaded' /tmp/$t.log | tail -15; }
done
g 60 shutdown; exit $bad
