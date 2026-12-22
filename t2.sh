sw_vers -productVersion; uname -m
t() { echo "--- $1"; shift; "$@"; echo "status $?"; }
t qsort python2.7 -c '
import ctypes
libc=ctypes.CDLL("/usr/lib/libSystem.B.dylib")
P=ctypes.POINTER(ctypes.c_int); C=ctypes.CFUNCTYPE(ctypes.c_int,P,P)
a=(ctypes.c_int*6)(5,3,9,1,7,2); libc.qsort(a,ctypes.c_size_t(6),ctypes.c_size_t(4),C(lambda x,y:x[0]-y[0]))
print(list(a)); assert list(a)==[1,2,3,5,7,9]'
t "3000 callbacks" python2.7 -c '
import ctypes
T=ctypes.CFUNCTYPE(ctypes.c_int,ctypes.c_int); D=ctypes.CFUNCTYPE(ctypes.c_double,ctypes.c_double)
for r in range(3):
    c=[T(lambda x,i=i:x+i) for i in range(3000)]; d=[D(lambda x,i=i:x*i) for i in range(300)]
    assert all(f(1)==1+i for i,f in enumerate(c)); assert all(f(1.5)==1.5*i for i,f in enumerate(d)); del c,d
print("called")'
t fork python2.7 -c '
import ctypes,os
T=ctypes.CFUNCTYPE(ctypes.c_int,ctypes.c_int); f=T(lambda x:x+1)
p=os.fork()
if not p: os._exit(0 if f(1)==2 and T(lambda x:x+2)(1)==3 else 1)
assert os.waitpid(p,0)[1]==0; print(f(41))'
