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
	: > "$out/darling"; : > "$out/sub"; : > "$out/build"; : > "$out/native"; : > "$out/cpu"; : > "$out/display"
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
			[[ $value != *//* ]] || die "request: BUILD takes a directory of the darling tree: $line"
			value=${value%/}
			[[ -n $value && $value != [-/]* && ! /$value/ =~ /\.\.?/ ]] || die "request: BUILD takes a directory of the darling tree: $line"
			case $value in
			src/external/darlingserver | src/startup/mldr)
				grep -qxF "$value" "$out/native" || echo "$value" >> "$out/native" ;;
			*)
				echo "$value" >> "$out/build" ;;
			esac ;;
		CPU)
			[[ $value =~ ^(arm64|x86_64)$ && ! -s $out/cpu ]] || die "request: one CPU=arm64 or CPU=x86_64: $line"
			echo "$value" > "$out/cpu" ;;
		DISPLAY)
			[[ $value == 1 && ! -s $out/display ]] || die "request: DISPLAY=1 at most once: $line"
			echo 1 > "$out/display" ;;
		*) die "request: unknown key: $key" ;;
		esac
	done < "$1"
	[[ -s $out/build || -s $out/native || ! -s $out/darling && ! -s $out/sub ]] || die "request: refs need at least one BUILD directory"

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

# merge <repository> <base> <ours> <theirs>: prints the merged tree; exit status 3 is a conflict
merge() {
	local result rc=0
	result=$(git -C "$1" merge-tree --write-tree --name-only --no-messages --merge-base="$2" "$3" "$4") || rc=$?
	if ((rc == 1)); then
		echo "guest-test: merge conflict in $1:" >&2
		sed 1d <<< "$result" >&2
		exit 3
	fi
	((rc == 0)) || exit "$rc"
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

native_mode=0
resolved() { if ((native_mode)); then echo "$2 $3"; else echo "$2 $3" | tee -a "$1/shas"; fi; } # <out> <name> <commit>
note() { if ((native_mode)); then echo "$2"; else echo "$2" | tee -a "$1/shas"; fi; } # <out> <line>: kept with the commits, so that it reaches the summary

# Runs the command in a subshell with errexit on (a condition would turn it off) and leaves its status
# in rc: 0, or 3 for a merge conflict. Anything else stops the script.
attempt() {
	set +e
	(set -e; "$@")
	rc=$?
	set -e
	((rc == 0 || rc == 3)) || exit "$rc"
}

# apply_ref <out> <repository> <name> <commit> <nightly's commit> <origin commit> <command>...
# Runs the command with a base commit appended: it puts base..commit onto the nightly. The base is
# upstream's, so that only the ref's own changes are taken; where that cannot work, the nightly's.
apply_ref() {
	local out=$1 repo=$2 name=$3 ref=$4 nightly=$5 origin_sha=$6 base bases fallback count why rc
	shift 6
	bases=$(git -C "$repo" merge-base --all "$ref" "$origin_sha")
	mapfile -t bases <<< "$bases"
	base=${bases[0]}
	count=$(git -C "$repo" rev-list --count "${bases[@]}" --not "$nightly")
	# a base that is the ref itself leaves nothing to take, right only if the nightly has the ref
	if [[ $base == "$ref" ]] && ((count > 0)); then
		why='already merged upstream'
	# as when one part of a combined branch is merged: a single base would drop that part
	elif ((${#bases[@]} > 1 && count > 0)); then
		why='partly merged upstream'
	else
		attempt "$@" "$base"
		if ((rc == 0)); then
			((count == 0)) || note "$out" "$name: $count upstream commits below the ref were left out; a test that fails to compile or link may need them"
			return
		fi
		why=conflict
	fi
	fallback=$(git -C "$repo" merge-base "$ref" "$nightly")
	[[ $why != conflict || $fallback != "$base" ]] || die "$name: conflicts with the nightly"
	attempt "$@" "$fallback"
	((rc == 0)) || die "$name: conflicts with the nightly, also with the upstream commits since"
	note "$out" "$name does not apply to the nightly alone ($why): taking it with the $count upstream commits since the nightly; \`after\` contains those too, but only in the BUILD directories: everything else is still the nightly's, so a failure in \`after\` can also come from that mix"
}

# darling_onto <base>: writes into $result the commit of the nightly plus base..$ref. Uses the
# caller's nightly, ref, owner_repo, pinlist, index and result.
darling_onto() {
	local base_side=$1 ref_side=$ref tree path old new cur merged sub_repo
	local -A pins=()
	moved_pins "$1" "$ref" > "$pinlist"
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
	commit . "$tree" "$nightly" > "$result"
}

# sub_onto <path> <ours> <theirs> <base>: writes the merged tree into $result
sub_onto() { merge "$1" "$4" "$2" "$3" > "$result"; }

# Every ref is applied as its net diff against upstream: merging the ref itself would also bring in
# everything upstream has gained since the nightly.
source_tree() {
	local out nightly head owner_repo='' ref='' origin_sha='' tree path old new cur merged sub_ref
	local pinlist result name native=0 darling_file sub_file cand
	local -a native_subs=()
	out=$(realpath "$1")
	[[ ${3:-} != --native ]] || native=1
	native_mode=$native
	export GIT_LFS_SKIP_SMUDGE=1
	export GIT_AUTHOR_NAME=guest-test GIT_AUTHOR_EMAIL=guest-test@invalid GIT_COMMITTER_NAME=guest-test GIT_COMMITTER_EMAIL=guest-test@invalid
	if ((native)); then
		darling_file=$out/darling.pinned
		sub_file=$out/sub.pinned
		[[ -f $darling_file && -f $sub_file ]] || die "native source missing pinned ref files"
	else
		: > "$out/shas"
		: > "$out/darling.pinned"
		: > "$out/sub.pinned"
		darling_file=$out/darling
		sub_file=$out/sub
	fi
	git clone -q --filter=blob:none --no-checkout "$GIT_BASE/darlinghq/darling.git" "$2"
	cd "$2"
	index=$(mktemp -u)
	pinlist=$(mktemp)
	result=$(mktemp)
	nightly=$(cat "$out/nightly")
	nightly=$(git rev-parse --verify "${nightly##*-}^{commit}")
	git checkout -q --detach "$nightly"
	head=$nightly
	resolved "$out" nightly "$nightly"

	read -r owner_repo ref origin_sha < "$darling_file" || true
	if [[ -n $owner_repo ]]; then
		name=$ref
		git fetch -q "$GIT_BASE/$owner_repo.git" "$ref"
		new=$(git rev-parse --verify 'FETCH_HEAD^{commit}')
		resolved "$out" "$owner_repo@$ref" "$new"
		if ((native)); then
			[[ -n $origin_sha ]] || die "darling.pinned missing origin commit"
			have . "$origin_sha" origin
		else
			origin_sha=$(git rev-parse origin/HEAD)
			echo "$owner_repo $new $origin_sha" > "$out/darling.pinned"
		fi
		ref=$new
		apply_ref "$out" . "$owner_repo@$name" "$ref" "$nightly" "$origin_sha" darling_onto
		head=$(cat "$result")
	fi

	while read -r path owner_repo sub_ref origin_sha <&3; do
		cur=$(pin "$head" "$path")
		[[ -n $cur ]] || die "$path is not a submodule of darling"
		init_sub "$path"
		have "$path" "$cur" origin
		git -C "$path" fetch -q "$GIT_BASE/$owner_repo.git" "$sub_ref"
		new=$(git -C "$path" rev-parse --verify 'FETCH_HEAD^{commit}')
		resolved "$out" "$owner_repo@$sub_ref" "$new"
		if ((native)); then
			[[ -n $origin_sha ]] || die "sub.pinned missing origin commit for $path"
			have "$path" "$origin_sha" origin
		else
			origin_sha=$(git -C "$path" rev-parse origin/HEAD)
			echo "$path $owner_repo $new $origin_sha" >> "$out/sub.pinned"
		fi
		apply_ref "$out" "$path" "$owner_repo@$sub_ref" "$new" "$cur" "$origin_sha" sub_onto "$path" "$cur" "$new"
		tree=$(cat "$result")
		if [[ $tree != "$(git -C "$path" rev-parse "$cur^{tree}")" ]]; then
			merged=$(commit "$path" "$tree" "$cur" "$new")
			keep "$path" "$merged"
			tree=$(setpin "$head" "$path" "$merged")
			head=$(commit . "$tree" "$nightly")
		fi
	done 3< "$sub_file"

	if [[ -s $darling_file || -s $sub_file ]]; then
		[[ $(git rev-parse "$head^{tree}") != "$(git rev-parse "$nightly^{tree}")" ]] ||
			die "the refs change nothing against the nightly (already in it, or already in upstream master)"
	fi
	git checkout -q --detach "$head"
	if ((native)); then
		for cand in src/external/darlingserver src/external/bootstrap_cmds src/external/cctools-port \
			src/external/cctools src/external/xnu src/external/architecture src/external/libpthread; do
			[[ -n $(pin "$head" "$cand") ]] || continue
			native_subs+=("$cand")
		done
		while read -r path _ _ <&3; do
			[[ -n $(pin "$head" "$path") ]] || continue
			case " ${native_subs[*]-} " in
			*" $path "*) ;;
			*) native_subs+=("$path") ;;
			esac
		done 3< "$sub_file"
		((${#native_subs[@]} == 0)) || git submodule update -q --init --recursive --depth 1 --jobs 8 -- "${native_subs[@]}"
	else
		git submodule update -q --init --recursive --depth 1 --jobs 8
	fi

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
source) source_tree "${@:2}" ;;
*) die "unknown command: ${1:-}" ;;
esac
