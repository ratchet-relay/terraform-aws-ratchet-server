#!/usr/bin/env bash
# ok and fail always succeed, so `test && ok || fail` is a plain if-then-else here.
# shellcheck disable=SC2015

# Apply the modules against moto and check what they made. See tests/integration/README.md.
#
#   MOTO_ENDPOINT   moto's address (default http://127.0.0.1:5055)
#   PROVIDER_PINS   latest (default) or minimum: pin each provider to the lowest version that the
#                   modules allow, with tests/integration/minimum_versions.py
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
FIXTURES=$HERE/fixtures
export MOTO_ENDPOINT=${MOTO_ENDPOINT:-http://127.0.0.1:5055}
PROVIDER_PINS=${PROVIDER_PINS:-latest}
WORK=$(mktemp -d)
FAILED=0

export TF_IN_AUTOMATION=1
export TF_INPUT=0
export TF_VAR_endpoint=$MOTO_ENDPOINT

cleanup() {
	for f in "$FIXTURES"/*/; do
		rm -rf "$f.terraform" "$f.terraform.lock.hcl" "$f"terraform.tfstate* "${f}versions_override.tf"
	done
	rm -rf "$WORK"
}
trap cleanup EXIT

ok() { echo "  ok    $*"; }
fail() {
	echo "  FAIL  $*"
	FAILED=1
}
moto() { python3 -I "$HERE/moto.py" "$@"; }
tf() { terraform -chdir="$FIXTURE" "$@"; }

# Same public key in a PEM private key and a PEM certificate.
key_matches_cert() {
	[ "$(openssl pkey -in "$1" -pubout)" = "$(openssl x509 -in "$2" -noout -pubkey)" ]
}

basic_constraints() {
	openssl x509 -in "$1" -noout -ext basicConstraints | tr -d ' \n'
}

uri_san() {
	openssl x509 -in "$1" -noout -ext subjectAltName | sed -n 's/^ *URI://p'
}

# start FIXTURE: init it with the chosen provider versions.
start() {
	FIXTURE=$FIXTURES/$1
	echo "== $1 (providers: $PROVIDER_PINS)"
	if [ "$PROVIDER_PINS" = minimum ]; then
		python3 -I "$HERE/minimum_versions.py" --override >"$FIXTURE/versions_override.tf"
	fi
	tf init -no-color >"$WORK/init.log" || {
		cat "$WORK/init.log"
		return 1
	}
	grep -E '^- Installed|^- Using' "$WORK/init.log" | sed 's/^/  /' || true
}

apply() {
	tf apply -auto-approve -no-color "$@" >"$WORK/apply.log" 2>&1 || {
		cat "$WORK/apply.log"
		return 1
	}
	ok "apply $*"
}

plan_is_clean() {
	if tf plan -detailed-exitcode -no-color "$@" >"$WORK/plan.log" 2>&1; then
		ok "second plan has no changes"
	else
		fail "second plan wants changes or failed:"
		grep -E '^\s+[-+~] |# |Error' "$WORK/plan.log" | head -20
	fi
}

destroy() {
	tf destroy -auto-approve -no-color "$@" >"$WORK/destroy.log" 2>&1 || {
		cat "$WORK/destroy.log"
		return 1
	}
	ok "destroy"
}

# Neither a PEM private key nor any line of a stored key or KEK may be in the state.
state_holds_no_keys() {
	local state
	state=$(tf state pull)
	if grep -q 'PRIVATE KEY' <<<"$state"; then
		fail "a PEM private key is in the state"
		return
	fi
	for f in "$@"; do
		local line
		line=$(grep -v -- '-----' "$f" | head -1)
		if [ -n "$line" ] && grep -qF -- "$line" <<<"$state"; then
			fail "$(basename "$f") is in the state"
			return
		fi
	done
	ok "no private key or KEK in the state"
}

# check_leaf DIR NAME CA URI EKU: the certificate verifies, matches its key, and names URI.
check_leaf() {
	local d=$1 name=$2 ca=$3 uri=$4 eku=$5
	openssl verify -CAfile "$ca" "$d/${name}_cert" >/dev/null 2>&1 && ok "$name verifies against its CA" || fail "$name does not verify"
	key_matches_cert "$d/${name}_key" "$d/${name}_cert" && ok "$name key matches its certificate" || fail "$name key does not match"
	[ "$(uri_san "$d/${name}_cert")" = "$uri" ] && ok "$name URI SAN is $uri" || fail "$name URI SAN is '$(uri_san "$d/${name}_cert")', not $uri"
	grep -q "$eku" <<<"$(openssl x509 -in "$d/${name}_cert" -noout -ext extendedKeyUsage)" && ok "$name EKU has $eku" || fail "$name EKU lacks $eku"
}

check_generated() {
	local d=$1 p=$1/ratchet_gen_
	# The tls provider cannot write pathlen:0, so the node CA has no limit (see modules/pki).
	# If this check fails because pathlen:0 appeared, the provider was fixed: update the README.
	local bc
	bc=$(basic_constraints "${p}ca_nodes_cert")
	[ "$bc" = "X509v3BasicConstraints:criticalCA:TRUE" ] && ok "node CA: CA:TRUE, no path length (known gap)" || fail "node CA basicConstraints changed: $bc"
	bc=$(basic_constraints "${p}ca_clients_cert")
	[ "$bc" = "X509v3BasicConstraints:criticalCA:TRUE,pathlen:1" ] && ok "client CA: pathlen:1" || fail "client CA: $bc"
	for ca in nodes clients; do
		key_matches_cert "${p}ca_${ca}_key" "${p}ca_${ca}_cert" && ok "$ca CA key matches its certificate" || fail "$ca CA key does not match"
	done
	for n in 0 1; do
		check_leaf "$d" "ratchet_gen_node_ratchet-$n" "${p}ca_nodes_cert" \
			"spiffe://example.org/node/ratchet-$n.mq.internal:7443" "TLS Web Server Authentication, TLS Web Client Authentication"
		local len
		len=$(base64 -d <"${p}node_ratchet-${n}_kek" | wc -c | tr -d ' ')
		[ "$len" = 32 ] && ok "ratchet-$n KEK is 32 bytes" || fail "ratchet-$n KEK is $len bytes"
	done
	for c in admin monitor; do
		check_leaf "$d" "ratchet_gen_client_$c" "${p}ca_clients_cert" "spiffe://example.org/rr/$c" "TLS Web Client Authentication"
	done
	state_holds_no_keys "$d"/*_key "$d"/*_kek
}

dump() {
	mkdir -p "$2"
	moto dump "$1" "$2"
}

# check_ca_key_policy NAME READER...: the secret denies reading and replacing it to all but READERs.
check_ca_key_policy() {
	local name=$1
	shift
	local policy
	policy=$(moto policy "$name")
	python3 -I -c '
import json, sys
p = json.loads(sys.argv[1] or "{}")
s = p.get("Statement", [{}])[0]
ok = (s.get("Effect") == "Deny" and s.get("Principal") == "*"
      and sorted(s.get("Action", [])) == ["secretsmanager:GetSecretValue", "secretsmanager:PutSecretValue", "secretsmanager:UpdateSecret"]
      and set(s.get("Condition", {}).get("ArnNotLike", {}).get("aws:PrincipalArn", [])) == set(sys.argv[2:]))
sys.exit(0 if ok else 1)
' "$policy" "$@" && ok "$name denies all but the CA key readers" || fail "$name policy: ${policy:-none}"
}

test_pki_generated() {
	start pki_generated || return 1
	apply || return 1
	dump ratchet/gen/ "$WORK/gen1" || return 1
	check_generated "$WORK/gen1"
	local readers
	readers=$(tf output -json ca_key_readers | python3 -I -c 'import json, sys; print(" ".join(json.load(sys.stdin)))')
	# shellcheck disable=SC2086 # one ARN per word
	for ca in nodes clients; do check_ca_key_policy "ratchet/gen/ca/$ca/key" $readers; done
	grep -qF 'arn:aws:iam::123456789012:role/ci-plan' <<<"$readers" && ok "ca_key_readers are added to the readers" || fail "readers: $readers"
	plan_is_clean

	apply -var key_version=2 || return 1
	dump ratchet/gen/ "$WORK/gen2" || return 1
	check_generated "$WORK/gen2"
	local p=ratchet_gen_
	for f in node_ratchet-0_key client_admin_key; do
		cmp -s "$WORK/gen1/$p$f" "$WORK/gen2/$p$f" && fail "$f did not change with key_version" || ok "$f changed with key_version"
	done
	for f in ca_nodes_key ca_clients_key node_ratchet-0_kek node_ratchet-1_kek; do
		cmp -s "$WORK/gen1/$p$f" "$WORK/gen2/$p$f" && ok "$f kept across key_version" || fail "$f changed with key_version"
	done
	plan_is_clean -var key_version=2
	destroy -var key_version=2 || return 1
}

test_pki_brought_ca() {
	start pki_brought_ca || return 1
	local d=$WORK/byo
	mkdir -p "$d"
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$d/ca.key" \
		-out "$d/ca.pem" -subj "/CN=brought node ca" -days 2 \
		-addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
		-addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null || return 1
	local arn
	arn=$(moto put brought/nodes-ca-key "$d/ca.key") || return 1
	local vars=(-var "node_ca_cert_file=$d/ca.pem" -var "node_ca_key_secret_arn=$arn")
	apply "${vars[@]}" || return 1
	if grep -q 'ca/nodes/key' <<<"$(moto names ratchet/byo/ca/)"; then
		fail "a node CA key secret was made for a brought CA"
	else
		ok "no node CA key secret for a brought CA"
	fi
	dump ratchet/byo/ "$d/out" || return 1
	check_leaf "$d/out" ratchet_byo_node_ratchet-0 "$d/ca.pem" \
		"spiffe://example.org/node/ratchet-0.mq.internal:7443" "TLS Web Server Authentication"
	cmp -s "$d/ca.pem" "$d/out/ratchet_byo_ca_nodes_cert" && ok "node CA cert secret holds the brought CA" || fail "node CA cert secret differs from the brought CA"
	state_holds_no_keys "$d/out"/*_key "$d/out"/*_kek "$d/ca.key"
	plan_is_clean "${vars[@]}"
	destroy "${vars[@]}" || return 1
}

test_wiring() {
	start wiring || return 1
	apply || return 1
	local fqdns ids
	fqdns=$(tf output -json fqdns)
	ids=$(tf output -json node_ids)
	[ "$fqdns" = '{"ratchet-0":"ratchet-0.mq.internal","ratchet-1":"ratchet-1.mq.internal","ratchet-2":"ratchet-2.mq.internal"}' ] && ok "fqdns" || fail "fqdns: $fqdns"
	grep -qF '"ratchet-2":"spiffe://example.org/node/ratchet-2.mq.internal:7443"' <<<"$ids" && ok "pki signs for the dns names" || fail "node_ids: $ids"
	[ "$(tf output -raw own_kms_used)" = true ] && ok "pki uses a KMS key made in the same apply" || fail "pki did not use the given KMS key"
	# No second-plan check: moto does not keep a zone's VPC association, so the plan adds it back.
	if tf plan -no-color -var existing_zone_name=other.internal >"$WORK/plan.log" 2>&1; then
		fail "an existing zone of another name was accepted"
	elif grep -q 'is not named other.internal' "$WORK/plan.log"; then
		ok "an existing zone of another name is refused"
	else
		fail "plan failed for another reason:"
		tail -20 "$WORK/plan.log"
	fi
	destroy || return 1
}

command -v terraform >/dev/null || { echo "terraform not found" >&2; exit 2; }
command -v openssl >/dev/null || { echo "openssl not found" >&2; exit 2; }
moto reset || { echo "moto does not answer at $MOTO_ENDPOINT" >&2; exit 2; }
terraform version | head -1

for t in test_pki_generated test_pki_brought_ca test_wiring; do
	if ! "$t"; then
		fail "$t stopped early"
	fi
done

if [ "$FAILED" = 0 ]; then
	echo "All integration checks passed."
else
	echo "Integration checks FAILED."
	exit 1
fi
