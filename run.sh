#!/usr/bin/env bash
# runs the EC private key test with sanitizers, then checks that it notices each deliberate mistake
set -uo pipefail
cd corecrypto
flags="-fsanitize=address,undefined -fno-sanitize-recover=all -w -Iinclude"; [ $(uname -m) = aarch64 ] && flags="$flags -D__arm64__"
size=(); [ -z "${M32:-}" ] || { flags="$flags -m32"; size=(-U__SIZE_TYPE__ "-D__SIZE_TYPE__=unsigned long"); }
mapfile -t src < <(sed -n '/set(corecrypto_sources/,/^)/p' CMakeLists.txt | grep 'src/' | grep -vE 'cckem|ccmlkem|cckyber|ccmldsa|ccxwing' | tr -d '\t ' | sort -u)
# size_t is unsigned long on 32-bit macOS and unsigned int on 32-bit Linux
build() { clang $flags "${size[@]}" "${src[@]}" tests/standalone/$1.c -o $1; }
bad=0
for t in ec_private_key_import ecc_generate_key ccder_malformed ecdsa_sign cczp_mod_recip cczp_mod_vectors ecdsa_p521 ecdh_shared_secret; do
	[ -f tests/standalone/$t.c ] || { echo "== $t: not in this version"; continue; }
	build $t && ./$t > $t.log 2>&1; rc=$?; echo "== $t: exit $rc, $(tail -1 $t.log)"; [ $rc = 0 ] || { grep -v ^PASS $t.log | head -40; bad=1; }
done
grep -c ^PASS ec_private_key_import.log
probe() { # <name> <file> <sed expression>
	cp $2 saved; sed -i "$3" $2; cmp -s saved $2 && { echo "probe $1: NOT APPLIED"; bad=1; }
	if build ec_private_key_import && timeout 300 ./ec_private_key_import > probe.log 2>&1; then echo "probe $1: NOT NOTICED"; bad=1; else echo "probe $1: noticed: $(grep -m1 -E 'FAIL|ERROR|error' probe.log)"; fi; cp saved $2; }
probe order src/ccec.c 's/ || ccn_cmp(n, k, ccec_cp_o(cp)) >= 0)/)/'
probe zero src/ccec.c 's/ || ccn_is_zero(n, k) || ccn_cmp/ || ccn_cmp/'
probe version src/ccder.c 's/der == NULL || \*version != 1/der == NULL/'
probe unused-bits src/ccder.c 's/ || field\[0\] != 0 || field + size/ || field + size/'
probe inner-length src/ccder.c 's/ || field + size != field_end)/)/'
probe curve-junk src/ccder.c 's/ccder_decode_oid(oid, field, field_end) != field_end/ccder_decode_oid(oid, field, field_end) == NULL/'
probe end-junk src/ccder.c 's/return der == end ? der : NULL;/return der ? end : NULL;/'
probe after-key src/ccec.c 's/end == NULL || end != data + length/end == NULL/'
probe after-key-type src/ccec.c 's/end != NULL && end == data + len ?/end != NULL ?/'
probe no-key src/ccec.c 's/end != NULL && end == data + len ?/end == data + len ?/'
probe lookup-bytes src/ccec.c 's/ccec_cp_prime_size(cp) != (keylen + 7) \/ 8/ccec_cp_prime_bitlen(cp) != keylen/'
exit $bad
