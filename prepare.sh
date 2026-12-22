#!/usr/bin/env bash
# usage: prepare.sh request <request> <tests> <out>    check both files, write their values into <out>
#        prepare.sh nightly <out>                      write the newest nightly's name into <out>
#        prepare.sh fetch <out> <macho|host-CPU>...    download that nightly, check it, unpack it into /
#        prepare.sh source <out> <directory>           clone darling at the nightly's commit plus the refs
set -euo pipefail
shopt -s inherit_errexit
NIGHTLY=https://objectstorage.eu-frankfurt-1.oraclecloud.com/n/frkl6trjljgg/b/darlinghq/o
GIT_BASE=${GIT_BASE:-https://github.com}

die() { echo "guest-test: $*" >&2; exit 1; }

request() {
	local out=$3 line key value tests=0
	local chars='[A-Za-z0-9._/@=:-]' repo='[A-Za-z0-9_][A-Za-z0-9._-]*/[A-Za-z0-9_][A-Za-z0-9._-]*' ref='[A-Za-z0-9._/][A-Za-z0-9._/=:@-]*'
	mkdir -p "$out"
	: > "$out/darling"; : > "$out/sub"; : > "$out/build"; : > "$out/cpu"
	while IFS= read -r line || [[ -n $line ]]; do
		[[ -z $line || $line == \#* ]] && continue
		[[ $line =~ ^([A-Z]+)=($chars+)$ ]] || die "request: bad line: $line"
		key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
		case $key in
		DARLING)
			[[ $value =~ ^($repo)@($ref)$ && ! -s $out/darling ]] || die "request: one DARLING=owner/repo@ref: $line"
			echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}" > "$out/darling" ;;
		SUB)
			[[ $value =~ ^(src/[A-Za-z0-9._/-]+)=($repo)@($ref)$ ]] || die "request: SUB=path=owner/repo@ref: $line"
			echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]}" >> "$out/sub" ;;
		BUILD)
			[[ $value != [-/]* && ! /$value/ =~ /\.\.?/ ]] || die "request: BUILD takes a directory of the darling tree: $line"
			echo "$value" >> "$out/build" ;;
		CPU)
			[[ $value =~ ^(arm64|x86_64)$ && ! -s $out/cpu ]] || die "request: one CPU=arm64 or CPU=x86_64: $line"
			echo "$value" > "$out/cpu" ;;
		*) die "request: unknown key: $key" ;;
		esac
	done < "$1"
	[[ -s $out/build || ! -s $out/darling && ! -s $out/sub ]] || die "request: refs need at least one BUILD directory"

	while IFS= read -r line || [[ -n $line ]]; do
		[[ $line =~ ^[1-9][0-9]*\ ([A-Za-z0-9._][A-Za-z0-9._/@=:-]*\.(c|m|sh|py))(\ $chars+)*$ && ! /${BASH_REMATCH[1]}/ =~ /\.\./ ]] ||
			die "tests: not '<seconds> <path.c|.m|.sh|.py> [arguments]': $line"
		tests=$((tests + 1))
	done < "$2"
	((tests > 0)) || die "tests: the list is empty"

	[[ -s $out/cpu ]] || printf '%s\n' arm64 x86_64 > "$out/cpu"
	local cpu os matrix=
	while read -r cpu; do
		os=ubuntu-24.04
		[[ $cpu != arm64 ]] || os=ubuntu-24.04-arm
		matrix+="${matrix:+,}{\"cpu\":\"$cpu\",\"os\":\"$os\"}"
	done < "$out/cpu"
	echo "[$matrix]" > "$out/matrix"
}

nightly() {
	local page start='' names='' name
	while :; do
		page=$(curl -fsS --retry 3 "$NIGHTLY?prefix=nightly/&fields=name&limit=1000${start:+&start=${start//\//%2F}}")
		names+=$(jq -r '.objects[].name' <<< "$page")$'\n'
		start=$(jq -r '.nextStartWith // empty' <<< "$page")
		[[ -n $start ]] || break
	done
	name=$(sed -nE 's#^(nightly/[0-9]{8}/darling-[0-9]{8}-[0-9a-f]{7,40})-SHA256SUMS$#\1#p' <<< "$names" | sort | tail -1)
	[[ -n $name ]] || die "no nightly found"
	echo "nightly: $name"
	echo "$name" > "$1/nightly"
}

fetch() {
	local name base part file tmp
	name=$(cat "$1/nightly"); base=${name##*/}
	shift
	tmp=$(mktemp -d)
	curl -fsS --retry 3 -o "$tmp/sums" "$NIGHTLY/${name//\//%2F}-SHA256SUMS"
	for part; do
		file=$base-$part.tar.xz
		curl -fsS --retry 3 -o "$tmp/$file" "$NIGHTLY/${name//\//%2F}-$part.tar.xz"
		grep -E "[ *]$file\$" "$tmp/sums" > "$tmp/check" || die "$file is not in SHA256SUMS"
		(cd "$tmp" && sha256sum -c check)
		tar -xJf "$tmp/$file" -C /
	done
}

# merge <repository> <base> <ours> <theirs>: prints the merged tree
merge() {
	local result
	result=$(git -C "$1" merge-tree --write-tree --name-only --no-messages --merge-base="$2" "$3" "$4") || {
		echo "guest-test: merge conflict in $1:" >&2
		sed 1d <<< "$result" >&2
		exit 1
	}
	echo "$result"
}

commit() { # <repository> <tree> [parent]...
	local repo=$1 tree=$2 parent parents=()
	shift 2
	for parent; do parents+=(-p "$parent"); done
	git -C "$repo" commit-tree "$tree" ${parents[@]+"${parents[@]}"} -m guest-test
}

# setpin <tree-ish> <path> <commit>: prints the darling tree with that submodule pin
setpin() {
	GIT_INDEX_FILE=$index git read-tree "$1"
	GIT_INDEX_FILE=$index git update-index --add --cacheinfo "160000,$3,$2"
	GIT_INDEX_FILE=$index git write-tree
}

pin() { # <tree-ish> <path>: the pinned commit, nothing if the path is not a submodule there
	git ls-tree "$1" -- "$2" | awk '$1 == "160000" { print $3 }'
}

# the changed pins between two commits of darling: "<old> <new> <path>"
moved_pins() {
	git diff-tree -r --no-renames "$1" "$2" | awk '$1 == ":160000" && $2 == "160000" { print $3, $4, $6 }'
}

repo_name() { # <submodule path>: the name of its repository
	local key url
	key=$(git config -f .gitmodules --get-regexp '\.path$' | awk -v p="$1" '$2 == p { sub(/\.path$/, "", $1); print $1 }')
	[[ -n $key ]] || die "$1 is not a submodule of darling"
	url=$(git config -f .gitmodules "$key.url")
	url=${url##*/}
	echo "${url%.git}"
}

# submodule update takes a commit only if a ref reaches it
keep() { git -C "$1" update-ref refs/guest-test "$2"; } # <submodule> <commit>

# the submodule with its history, to merge in
init_sub() { git submodule update -q --init --filter=blob:none -- "$1"; }

have() { # <repository> <commit> <url>...: fetches the commit unless it is there
	local repo=$1 sha=$2 url
	shift 2
	GIT_NO_LAZY_FETCH=1 git -C "$repo" cat-file -e "$sha^{commit}" 2>/dev/null && return
	for url; do
		git -C "$repo" fetch -q "$url" "$sha" && return
	done
	die "$repo: cannot fetch $sha"
}

resolved() { echo "$2 $3" | tee -a "$1/shas"; } # <out> <name> <commit>

# Every ref is applied as its net diff against upstream: merging the ref itself would also bring in
# everything upstream has gained since the nightly.
source_tree() {
	local out nightly head owner_repo='' ref='' base base_side ref_side tree path old new cur merged sub_repo sub_ref
	local pinlist
	local -A pins=()
	out=$(realpath "$1")
	export GIT_LFS_SKIP_SMUDGE=1
	export GIT_AUTHOR_NAME=guest-test GIT_AUTHOR_EMAIL=guest-test@invalid GIT_COMMITTER_NAME=guest-test GIT_COMMITTER_EMAIL=guest-test@invalid
	: > "$out/shas"
	git clone -q --filter=blob:none --no-checkout "$GIT_BASE/darlinghq/darling.git" "$2"
	cd "$2"
	index=$(mktemp -u)
	pinlist=$(mktemp)
	nightly=$(cat "$out/nightly")
	nightly=$(git rev-parse --verify "${nightly##*-}^{commit}")
	git checkout -q --detach "$nightly"
	head=$nightly
	resolved "$out" nightly "$nightly"

	read -r owner_repo ref < "$out/darling" || true
	if [[ -n $owner_repo ]]; then
		git fetch -q "$GIT_BASE/$owner_repo.git" "$ref"
		new=$(git rev-parse --verify 'FETCH_HEAD^{commit}')
		resolved "$out" "$owner_repo@$ref" "$new"
		ref=$new
		base=$(git merge-base "$ref" origin/HEAD)
		base_side=$base ref_side=$ref
		moved_pins "$base" "$ref" > "$pinlist"
		# git calls a pin that both sides moved a conflict: merge inside the submodule, and take the
		# pin out of the merge of darling
		while read -r old new path <&3; do
			cur=$(pin "$nightly" "$path")
			[[ -n $cur ]] || continue
			init_sub "$path"
			sub_repo=$(repo_name "$path")
			have "$path" "$new" "$GIT_BASE/${owner_repo%/*}/$sub_repo.git" origin
			have "$path" "$old" origin
			if [[ $cur == "$old" ]]; then
				merged=$new
			elif [[ $cur == "$new" ]]; then
				merged=$cur
			else
				tree=$(merge "$path" "$old" "$cur" "$new")
				merged=$cur
				[[ $tree == "$(git -C "$path" rev-parse "$cur^{tree}")" ]] || merged=$(commit "$path" "$tree" "$cur" "$new")
			fi
			keep "$path" "$merged"
			pins[$path]=$merged
			tree=$(setpin "$base_side" "$path" "$cur")
			base_side=$(commit . "$tree")
			tree=$(setpin "$ref_side" "$path" "$cur")
			ref_side=$(commit . "$tree")
		done 3< "$pinlist"
		tree=$(merge . "$base_side" "$nightly" "$ref_side")
		for path in "${!pins[@]}"; do
			tree=$(setpin "$tree" "$path" "${pins[$path]}")
		done
		head=$(commit . "$tree" "$nightly")
	fi

	while read -r path owner_repo sub_ref <&3; do
		cur=$(pin "$head" "$path")
		[[ -n $cur ]] || die "$path is not a submodule of darling"
		init_sub "$path"
		have "$path" "$cur" origin
		git -C "$path" fetch -q "$GIT_BASE/$owner_repo.git" "$sub_ref"
		new=$(git -C "$path" rev-parse --verify 'FETCH_HEAD^{commit}')
		resolved "$out" "$owner_repo@$sub_ref" "$new"
		base=$(git -C "$path" merge-base "$new" origin/HEAD)
		tree=$(merge "$path" "$base" "$cur" "$new")
		if [[ $tree != "$(git -C "$path" rev-parse "$cur^{tree}")" ]]; then
			merged=$(commit "$path" "$tree" "$cur" "$new")
			keep "$path" "$merged"
			tree=$(setpin "$head" "$path" "$merged")
			head=$(commit . "$tree" "$nightly")
		fi
	done 3< "$out/sub"

	if [[ -s $out/darling || -s $out/sub ]]; then
		[[ $(git rev-parse "$head^{tree}") != "$(git rev-parse "$nightly^{tree}")" ]] ||
			die "the refs change nothing against the nightly (already in it, or already in upstream master)"
	fi
	git checkout -q --detach "$head"
	git submodule update -q --init --recursive --depth 1 --jobs 8

	echo "source changes against the nightly ($nightly):"
	git diff --stat "$nightly" "$head"
	moved_pins "$nightly" "$head" > "$pinlist"
	while read -r old new path <&3; do
		echo "in $path:"
		git -C "$path" diff --stat "$old" "$new"
	done 3< "$pinlist"
}

case ${1:-} in
request) request "${@:2}" ;;
nightly) nightly "$2" ;;
fetch) fetch "${@:2}" ;;
source) source_tree "$2" "$3" ;;
*) die "unknown command: ${1:-}" ;;
esac
