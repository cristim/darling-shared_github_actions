P=/Volumes/SystemRoot/work
sw_vers -productVersion; uname -m; file -b /usr/bin/python2.7 2>/dev/null
t() { echo "--- $1"; shift; "$@"; echo "status $?"; }
t control python2.7 -c 'import sys; print(sys.version)'
t _ctypes python2.7 -c 'import _ctypes; h=_ctypes.dlopen("/usr/lib/libSystem.B.dylib",2); print(_ctypes.call_function(_ctypes.dlsym(h,"getpid"),()))'
t avutil python2.7 -c 'import _ctypes; h=_ctypes.dlopen("/usr/lib/native/libavutil.dylib",2); v=_ctypes.call_function(_ctypes.dlsym(h,"avutil_version"),()); print(v>>16, v>>8&255, v&255)'
for i in 1 2 3; do t "import ctypes $i" python2.7 -c 'import ctypes; print("imported")'; done
t callback python2.7 -c '
import ctypes
T=ctypes.CFUNCTYPE(ctypes.c_int,ctypes.c_int,ctypes.c_int)
print(T(lambda a,b:a+b)(40,2))'
echo DONE
