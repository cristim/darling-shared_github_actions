#!/bin/bash
# setup.sh <files> <tag>: a package whose build compiles <files> slow C++ files through ccache, like the darling one
set -e
sudo apt-get update -q >/dev/null; sudo apt-get install -y -q devscripts debhelper ccache ninja-build clang >/dev/null
sudo tee /etc/ccache.conf >/dev/null <<EOF
cache_dir = ${HOME}/.ccache
max_size = 10G
compiler_check = content
sloppiness = time_macros,include_file_mtime,include_file_ctime
EOF
mkdir -p ~/.ccache toy/src
( echo 'rule cc'; echo '  command = ccache clang++ -O1 -g -c $in -o $out'
for i in $(seq "$1"); do printf '#include <bits/stdc++.h>\nstd::map<std::string,std::regex> v%s_%s;\n' "$2" "$i" > "toy/src/$2$i.cc"; echo "build src/$2$i.o: cc src/$2$i.cc"; done ) > toy/build.ninja
