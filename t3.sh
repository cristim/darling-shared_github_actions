t() { echo "--- $1"; shift; "$@"; echo "status $?"; }
t ruby /usr/bin/ruby -v
t "require fiddle" /usr/bin/ruby -e 'require "fiddle"; puts Fiddle::Function.new(Fiddle::Handle::DEFAULT["getpid"],[],Fiddle::TYPE_INT).call > 0'
t "fiddle closure" /usr/bin/ruby -e 'require "fiddle"; I=Fiddle::TYPE_INT; K=Class.new(Fiddle::Closure){def call(a); a+2; end}
2000.times{|i| c=K.new(I,[I]); r=Fiddle::Function.new(c,[I],I).call(i); raise r.to_s unless r==i+2; GC.start if i%500==0}; puts "called"'
