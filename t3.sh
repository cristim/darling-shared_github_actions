t() { echo "--- $1"; shift; "$@"; echo "status $?"; }
t ruby /usr/bin/ruby -v
t "require fiddle" /usr/bin/ruby -e 'require "fiddle"; puts Fiddle::Function.new(Fiddle::Handle::DEFAULT["getpid"],[],Fiddle::TYPE_INT).call > 0'
t "fiddle closure" /usr/bin/ruby -e 'require "fiddle"; c=Class.new(Fiddle::Closure){def call(a); a+2; end}.new(Fiddle::TYPE_INT,[Fiddle::TYPE_INT]); puts Fiddle::Function.new(c,[Fiddle::TYPE_INT],Fiddle::TYPE_INT).call(40)'
