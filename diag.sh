#!/usr/bin/env bash
# usage, as root after "run.sh setup": diag.sh <build> <logs>
# where do xattr (new regression), Python's ctypes test and top (both fail on the nightly too) crash?
set -uo pipefail
build=$(realpath "$1"); mkdir -p "$2" /work; logs=$(realpath "$2")
cp -R "$build/t" /work/; chmod -R a+rx /work; cpu=$(uname -m); cpu=${cpu/aarch64/arm64}
tar -xf "$build/overlay.tar" -C / --keep-directory-symlink --no-overwrite-dir
as() { runuser -u tester -- env DPREFIX=/prefix/x PATH="$PATH:/opt/darling/bin" "$@" < /dev/null; }
run() { local n=$1; shift; timeout -k 5 90 runuser -u tester -- env DPREFIX=/prefix/x PATH="$PATH:/opt/darling/bin" darling shell "$@" < /dev/null > "$logs/$n.txt" 2>&1; echo "$n exit $?" | tee -a "$logs/results"; }
trace() { local n=$1; shift; timeout -k 5 90 ./crashtrace runuser -u tester -- env DPREFIX=/prefix/x PATH="$PATH:/opt/darling/bin" darling shell "$@" < /dev/null > "$logs/$n.trace.txt" 2>&1
	timeout 20 runuser -u tester -- env DPREFIX=/prefix/x PATH="$PATH:/opt/darling/bin" darling shutdown > /dev/null 2>&1; pkill -KILL -u tester; sleep 1; }
run boot true
run setup bash -c 'echo x > /tmp/xf; ls -l /usr/bin/xattr* /usr/bin/python*; cat /usr/bin/xattr-2.7'
run write /usr/bin/xattr -w org.t v /tmp/xf
run direct /usr/bin/python2.7 -v /usr/bin/xattr-2.7 -w org.t v /tmp/xf
run pkgres /usr/bin/python2.7 -c 'import pkg_resources; print("ok")'
# the steps of pkg_resources one by one, unbuffered, so the last line names the one that crashes
run steps /usr/bin/python2.7 -u -c '
import sys
def step(name, f):
    print(name); f(); print("  ok")
for m in ("zipimport", "pkgutil", "plistlib", "email.parser", "tempfile", "inspect", "platform", "ctypes", "xattr", "setuptools._vendor", "pkg_resources.extern"):
    try: step("import " + m, lambda: __import__(m))
    except ImportError as e: print("  %s" % e)
import platform, plistlib, tempfile, os
step("mac_ver", lambda: platform.mac_ver())
step("plist", lambda: plistlib.readPlist("/System/Library/CoreServices/SystemVersion.plist"))
step("mkstemp", lambda: tempfile.mkstemp())
step("uname", lambda: platform.uname())
step("listdir", lambda: [os.listdir(p) for p in sys.path if os.path.isdir(p)])
step("importers", lambda: [__import__("pkgutil").get_importer(p) for p in sys.path])
import pkg_resources.extern.pyparsing, pkg_resources.extern.packaging.markers
'
run debug bash -c 'VERSIONER_DEBUG=1 /usr/bin/xattr -w org.t v /tmp/xf'
run netstat bash -c '/usr/sbin/netstat -an -p tcp; echo "exit $?"; /usr/sbin/netstat -an | head -20'
run ctypes python2.7 "/Volumes/SystemRoot/work/t/$cpu/05"
timeout 20 runuser -u tester -- env DPREFIX=/prefix/x PATH="$PATH:/opt/darling/bin" darling shutdown > /dev/null 2>&1; pkill -KILL -u tester; sleep 1
trace xattr /usr/bin/xattr -w org.t v /tmp/xf
trace ctypes python2.7 "/Volumes/SystemRoot/work/t/$cpu/05"
trace top /usr/bin/top -l 1
for f in "$logs"/*.trace.txt; do echo "=== $f"; head -45 "$f"; done
