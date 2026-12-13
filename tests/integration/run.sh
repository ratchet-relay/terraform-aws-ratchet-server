#!/usr/bin/env bash
# ok and fail always succeed, so `test && ok || fail` is a plain if-then-else here.
# shellcheck disable=SC2015

# Apply the modules against moto and check what they made. See tests/integration/README.md.
#
#   MOTO_ENDPOINT   moto's address (default http://127.0.0.1:5055)
#   PROVIDER_PINS   latest (default) or minimum: pin each provider to the lowest version that the
#                   modules of each fixture allow, with tests/integration/minimum_versions.py
#   TESTS           the tests to run, by function name (default: all), such as TESTS=test_restore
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

# A run that stops before its end fails, whatever status the shell had: bash 3.2 can exit 0
# after an unbound variable.
FINISHED=0
cleanup() {
	local status=$?
	if [ "$FINISHED" != 1 ] && [ "$status" = 0 ]; then
		echo "Integration checks FAILED: the run stopped early." >&2
		status=1
	fi
	for f in "$FIXTURES"/*/; do
		rm -rf "$f.terraform" "$f.terraform.lock.hcl" "$f"terraform.tfstate* "${f}versions_override.tf"
	done
	rm -rf "$WORK"
	exit "$status"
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
		python3 -I "$HERE/minimum_versions.py" --override "$FIXTURE" >"$WORK/versions_override.tf" || return 1
		mv "$WORK/versions_override.tf" "$FIXTURE/versions_override.tf"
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

# enddate FILE: the certificate's notAfter, in RFC 3339 UTC.
enddate() {
	python3 -I -c '
import datetime, sys
print(datetime.datetime.strptime(sys.argv[1], "%b %d %H:%M:%S %Y GMT").strftime("%Y-%m-%dT%H:%M:%SZ"))
' "$(openssl x509 -in "$1" -noout -enddate | cut -d= -f2)"
}

# check_expiry DIR PREFIX NODE=CERT...: certificate_expiry gives each dumped certificate's notAfter,
# and node_certificate_expiry gives each NODE the end date of CERT, the first it depends on.
check_expiry() {
	local d=$1 p=$2 all nodes k t bad=
	shift 2
	all=$(tf output -json certificate_expiry)
	nodes=$(tf output -json node_certificate_expiry)
	while read -r k t; do
		[ "$(enddate "$d/$p${k//\//_}_cert")" = "$t" ] || bad="$bad $k=$t"
	done < <(json_get "$all" '"\n".join(k + " " + v for k, v in sorted(c.items()))')
	[ -z "$bad" ] && [ "$(json_get "$all" 'len(c)')" = "$(find "$d" -name "${p}*_cert" | wc -l | tr -d ' ')" ] &&
		ok "certificate_expiry gives every certificate's end date, in UTC" || fail "certificate_expiry:$bad ($all)"
	for n in "$@"; do
		[ "$(json_get "$nodes" "c['${n%%=*}']")" = "$(json_get "$all" "c['${n#*=}']")" ] &&
			ok "node_certificate_expiry of ${n%%=*} is the end of ${n#*=}" || fail "node_certificate_expiry: $nodes"
	done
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
	check_expiry "$WORK/gen1" ratchet_gen_ ratchet-0=node/ratchet-0 ratchet-1=node/ratchet-1
	local readers
	readers=$(tf output -json ca_key_readers | python3 -I -c 'import json, sys; print(" ".join(json.load(sys.stdin)))')
	# shellcheck disable=SC2086 # one ARN per word
	for ca in nodes clients; do check_ca_key_policy "ratchet/gen/ca/$ca/key" $readers; done
	grep -qF 'arn:aws:iam::123456789012:role/ci-plan' <<<"$readers" && ok "ca_key_readers are added to the readers" || fail "readers: $readers"
	plan_is_clean

	apply -var key_version=2 || return 1
	dump ratchet/gen/ "$WORK/gen2" || return 1
	check_generated "$WORK/gen2"
	check_expiry "$WORK/gen2" ratchet_gen_ ratchet-0=node/ratchet-0 ratchet-1=node/ratchet-1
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
	# The brought CA lasts 2 days, less than the node's certificate: it is what the node runs out of.
	check_expiry "$d/out" ratchet_byo_ ratchet-0=ca/nodes
	state_holds_no_keys "$d/out"/*_key "$d/out"/*_kek "$d/ca.key"
	plan_is_clean "${vars[@]}"
	destroy "${vars[@]}" || return 1
}

# sign_requests DIR: sign every CSR of certificates_to_sign with the CA keys in DIR/cakeys, as
# rr_certgen does, into DIR/signed/<path>/<name>.crt, with server-ca.crt next to a client's.
sign_requests() {
	local d=$1 reqs p ca eku
	reqs=$(tf output -json certificate_requests)
	for p in $(json_get "$(tf output -json certificates_to_sign)" '" ".join(c)'); do
		ca=$(json_get "$reqs" "c['$p']['ca']")
		eku=clientAuth
		[ "$ca" = nodes ] && eku=serverAuth,clientAuth
		mkdir -p "$d/req/${p%/*}" "$d/signed/$p"
		json_get "$reqs" "c['$p']['csr_pem']" >"$d/req/$p.csr"
		printf '%s\n' "basicConstraints=critical,CA:FALSE" "keyUsage=critical,digitalSignature" \
			"extendedKeyUsage=$eku" "subjectAltName=URI:$(json_get "$reqs" "c['$p']['uri']")" >"$d/req/$p.ext"
		openssl x509 -req -in "$d/req/$p.csr" -CA "$d/ca/$ca-ca.pem" -CAkey "$d/cakeys/$ca-ca.key" \
			-out "$d/signed/$p/${p#*/}.crt" -days 90 -extfile "$d/req/$p.ext" \
			-set_serial "0x$(openssl rand -hex 15)" 2>/dev/null || return 1
		[ "$ca" = nodes ] || cp "$d/ca/nodes-ca.pem" "$d/signed/$p/server-ca.crt"
	done
}

# to_sign_is JSON-LIST: certificates_to_sign is exactly that.
to_sign_is() {
	local got
	got=$(tf output -json certificates_to_sign)
	[ "$got" = "$1" ] && ok "certificates_to_sign is $1" || fail "certificates_to_sign is $got, not $1"
}

# check_offline DIR: what an offline cluster with every certificate signed holds.
check_offline() {
	local d=$1 p=ratchet_off_
	for n in 0 1; do
		check_leaf "$d" "${p}node_ratchet-$n" "$WORK/off/ca/nodes-ca.pem" \
			"spiffe://example.org/node/ratchet-$n.mq.internal:7443" "TLS Web Server Authentication, TLS Web Client Authentication"
	done
	check_leaf "$d" "${p}client_admin" "$WORK/off/ca/clients-ca.pem" "spiffe://example.org/rr/admin" "TLS Web Client Authentication"
	check_expiry "$d" "$p" ratchet-0=node/ratchet-0 ratchet-1=node/ratchet-1
	state_holds_no_keys "$d"/*_key "$d"/*_kek "$WORK/off/cakeys"/*.key
}

test_pki_offline() {
	start pki_offline || return 1
	local d=$WORK/off ca
	mkdir -p "$d/ca" "$d/cakeys" "$d/signed"
	for ca in nodes:0 clients:1; do
		openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$d/cakeys/${ca%:*}-ca.key" \
			-out "$d/ca/${ca%:*}-ca.pem" -subj "/CN=offline ${ca%:*} ca" -days 365 \
			-addext "basicConstraints=critical,CA:TRUE,pathlen:${ca#*:}" \
			-addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null || return 1
	done
	local vars=(-var "ca_dir=$d/ca" -var "signed_dir=$d/signed")

	# First apply: keys and CSRs, no certificate.
	apply "${vars[@]}" || return 1
	grep -q '/key$' <<<"$(moto names ratchet/off/ca/)" && fail "a CA key secret was made for an offline CA" || ok "no CA key secret for an offline CA"
	[ "$(tf output -json ca_key_readers)" = '[]' ] && ok "no CA key readers" || fail "ca_key_readers: $(tf output -json ca_key_readers)"
	to_sign_is '["client/admin","node/ratchet-0","node/ratchet-1"]'
	dump ratchet/off/ "$d/out0" || return 1
	[ -f "$d/out0/ratchet_off_node_ratchet-0_key" ] && [ ! -e "$d/out0/ratchet_off_node_ratchet-0_cert" ] &&
		ok "a node has its key and no certificate before signing" || fail "before signing: $(ls "$d/out0")"
	[ "$(tf output -json node_certificate_expiry)" = '{"ratchet-0":null,"ratchet-1":null}' ] &&
		ok "a node with no certificate has no end date" || fail "node_certificate_expiry: $(tf output -json node_certificate_expiry)"
	plan_is_clean "${vars[@]}"

	# Second apply: the signed certificates are stored.
	sign_requests "$d" || return 1
	apply "${vars[@]}" || return 1
	to_sign_is '[]'
	dump ratchet/off/ "$d/out1" || return 1
	check_offline "$d/out1"
	plan_is_clean "${vars[@]}"

	# Within the renewal window, a stored certificate is listed again, and stays stored.
	apply "${vars[@]}" -var cert_early_renewal_hours=2400 || return 1
	to_sign_is '["client/admin","node/ratchet-0","node/ratchet-1"]'
	apply "${vars[@]}" || return 1
	to_sign_is '[]'

	# A certificate for another node's key is not stored: ratchet-0 keeps its own.
	local mine=$d/signed/node/ratchet-0/ratchet-0.crt
	cp "$mine" "$d/mine.crt"
	cp "$d/signed/node/ratchet-1/ratchet-1.crt" "$mine"
	apply "${vars[@]}" || return 1
	to_sign_is '["node/ratchet-0"]'
	dump ratchet/off/ "$d/swap" || return 1
	cmp -s "$d/out1/ratchet_off_node_ratchet-0_cert" "$d/swap/ratchet_off_node_ratchet-0_cert" &&
		ok "a certificate for another key is not stored" || fail "ratchet-0 now holds another node's certificate"
	cp "$d/mine.crt" "$mine"
	apply "${vars[@]}" || return 1
	to_sign_is '[]'

	# New keys: the old certificates no longer count, until the new CSRs are signed.
	apply "${vars[@]}" -var key_version=2 || return 1
	to_sign_is '["client/admin","node/ratchet-0","node/ratchet-1"]'
	dump ratchet/off/ "$d/out2" || return 1
	cmp -s "$d/out1/ratchet_off_node_ratchet-0_key" "$d/out2/ratchet_off_node_ratchet-0_key" && fail "the key did not change with key_version" || ok "the key changed with key_version"
	if [ -e "$d/out2/ratchet_off_node_ratchet-0_cert" ]; then
		cmp -s "$d/out1/ratchet_off_node_ratchet-0_cert" "$d/out2/ratchet_off_node_ratchet-0_cert" &&
			ok "the old certificate stays in its secret until the new one is applied" || fail "the certificate changed before signing"
	else
		fail "the old certificate was removed from its secret"
	fi
	plan_is_clean "${vars[@]}" -var key_version=2
	sign_requests "$d" || return 1
	apply "${vars[@]}" -var key_version=2 || return 1
	to_sign_is '[]'
	dump ratchet/off/ "$d/out3" || return 1
	check_offline "$d/out3"
	plan_is_clean "${vars[@]}" -var key_version=2
	destroy "${vars[@]}" -var key_version=2 || return 1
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

# plan_changes_only FIXTURE-ARGS... -- ADDRESS...: the plan replaces and destroys nothing, and
# updates only the resources named, which moto reports back wrong.
plan_changes_only() {
	local args=()
	while [ "$1" != -- ]; do
		args+=("$1")
		shift
	done
	shift
	tf plan -no-color ${args[@]+"${args[@]}"} >"$WORK/plan.log" 2>&1 || {
		fail "plan failed:"
		tail -20 "$WORK/plan.log"
		return
	}
	local changed unexpected=
	changed=$(sed -n 's/^  # \(.*\) will be updated in-place$/\1/p' "$WORK/plan.log")
	while read -r a; do
		[ -n "$a" ] || continue
		grep -qxF -- "$a" <<<"$(printf '%s\n' "$@")" || unexpected="$unexpected $a"
	done <<<"$changed"
	if grep -qE 'must be replaced|will be destroyed|will be created' "$WORK/plan.log"; then
		fail "second plan replaces, creates or destroys:"
		grep -E '^  # ' "$WORK/plan.log" | head -20
	elif [ -n "$unexpected" ]; then
		fail "second plan updates$unexpected"
	else
		ok "second plan changes nothing but moto's known misreports"
	fi
}

# destroy_nodes ARGS...: destroy a fixture with EC2 nodes. moto keeps a terminated instance's
# primary interface attached and refuses to detach it, so the interfaces cannot be destroyed:
# drop them from the state when that is the only error.
destroy_nodes() {
	if ! tf destroy -auto-approve -no-color "$@" >"$WORK/destroy.log" 2>&1; then
		if [ "$(grep -c '^Error: ' "$WORK/destroy.log")" != "$(grep -c '^Error: detaching EC2 Network Interface' "$WORK/destroy.log")" ] ||
			! grep -q 'device index 0 and networkCard index 0 cannot be detached' "$WORK/destroy.log"; then
			cat "$WORK/destroy.log"
			return 1
		fi
		tf state list | grep 'aws_network_interface\.this$' | while read -r a; do tf state rm "$a" >/dev/null; done
	fi
	destroy "$@"
}

# json_get JSON PYTHON-EXPRESSION: print the expression of the parsed JSON, named c.
json_get() {
	python3 -I -c 'import json, sys; c = json.loads(sys.argv[1]); print(eval(sys.argv[2]))' "$1" "$2"
}

# replaced_only BEFORE AFTER NODE...: between two cluster outputs, the instances of exactly the
# NODEs changed, and every node kept its IP and data volume.
replaced_only() {
	python3 -I -c '
import json, sys
b, a = json.loads(sys.argv[1]), json.loads(sys.argv[2])
want = set(sys.argv[3:])
got = {k for k in b["instance_ids"] if b["instance_ids"][k] != a["instance_ids"][k]}
kept = all(b[o][k] == a[o][k] for o in ("private_ips", "data_volume_ids") for k in b[o])
sys.exit(0 if got == want and kept else 1)
' "$@"
}

# check_monitoring CLUSTER NODE...: the log group has a stream for each NODE, the nodes that
# report, and no other; every node has its status check alarms on its current instance, and each
# NODE a certificate alarm on its own metric; every alarm notifies the topic.
check_monitoring() {
	local c=$1 streams alarms
	shift
	streams=$(moto streams /ratchet/it | tr '\n' ' ')
	[ "$streams" = "$(printf '%s ' "$@")" ] && ok "the log group has a stream for each reporting node: $*" || fail "log streams: $streams"
	alarms=$(moto alarms ratchet-it-)
	python3 -I -c '
import json, sys
c, got, reporting = json.loads(sys.argv[1]), json.loads(sys.argv[2]), set(sys.argv[3:])
m = c["monitoring"]
want = {}
for k, i in c["instance_ids"].items():
    for check, name in m["alarm_names"][k].items():
        if check == "certificate":
            want[name] = ("Ratchet", {"Cluster": "it", "Node": k})
        else:
            want[name] = ("AWS/EC2", {"InstanceId": i})
certs = {k for k in c["instance_ids"] if "certificate" in m["alarm_names"][k]}
ok = (set(got) == set(want) and certs == reporting
      and all((a["namespace"], a["dimensions"]) == want[n] and a["actions"] == [m["alarm_topic_arn"]] for n, a in got.items()))
sys.exit(0 if ok else 1)
' "$c" "$alarms" "$@" && ok "each node has its alarms on its current instance, all notifying the topic" || fail "alarms: $alarms"
}

test_ec2_cluster() {
	start ec2_cluster || return 1
	apply || return 1
	local before after
	before=$(tf output -json cluster)

	[ "$(json_get "$before" 'c["endpoints"]["ratchet-1"]')" = ratchet-1.mq.internal:7443 ] && ok "endpoints are the zone names" || fail "endpoints: $before"
	[ "$(json_get "$before" 'c["private_ips"]["ratchet-1"]')" = 10.0.2.50 ] && ok "a fixed private IP is used" || fail "private_ips: $before"
	local found
	found=$(json_get "$before" '"\n".join(c["found_cluster"])')
	grep -qxF 'rr_cluster start-cluster --node=ratchet-0.mq.internal:7443 --node=ratchet-1.mq.internal:7443 --node=ratchet-2.mq.internal:7443 --cert=ADMIN_CERT --key=ADMIN_KEY --ca=nodes-ca.pem' <<<"$found" &&
		grep -q '^rr_cluster add-node --read-only --node=replica-0.mq.internal:7443 ' <<<"$found" &&
		[ "$(wc -l <<<"$found" | tr -d ' ')" = 2 ] && ok "found_cluster: start-cluster with the clustered nodes, add-node for the replica" || fail "found_cluster: $found"

	local conf missing=
	conf=$(json_get "$before" 'c["rr_conf"]["replica-0"]')
	for line in 'server_role = read_replica' 'zone = us-east-1a' 'listen_port = 7443' \
		'tls_cert = /etc/ratchet/tls/server.pem' 'peer_tls_ca = /etc/ratchet/tls/nodes-ca.pem' \
		'admin_principal = spiffe://example.org/admin' 'kek_path = /etc/ratchet/keys/kek.bin' \
		'file_encryption_enabled = true' 'txlog_file_bytes = 512MB' 'file = stderr'; do
		grep -qxF -- "$line" <<<"$conf" || missing="$missing; $line"
	done
	grep -qxF 'zone = us-east-1c' <<<"$(json_get "$before" 'c["rr_conf"]["ratchet-2"]')" || missing="$missing; ratchet-2 zone"
	[ -z "$missing" ] && ok "rr.conf has the role, zone, TLS files, KEK and settings" || fail "rr.conf lacks${missing#;}"
	if command -v rrd >/dev/null; then
		mkdir -p "$WORK/conf/data"
		json_get "$before" 'c["rr_conf"]["ratchet-0"]' >"$WORK/conf/rr.conf"
		rrd --config "$WORK/conf/rr.conf" -D "$WORK/conf/data" --check >/dev/null 2>&1 && ok "rrd accepts the rr.conf" || fail "rrd --check: $(rrd --config "$WORK/conf/rr.conf" -D "$WORK/conf/data" --check 2>&1)"
	fi

	plan_changes_only -- \
		'module.cluster.module.security_groups.aws_vpc_security_group_ingress_rule.peers'

	[ "$(json_get "$before" 'c["monitoring"]["log_group_name"]')" = /ratchet/it ] && ok "monitoring: the log group is /ratchet/<name>" || fail "monitoring: $before"
	check_monitoring "$before" ratchet-0 ratchet-1 ratchet-2

	[ "$(json_get "$before" 'c["images"]["ratchet-0"]')" = ghcr.io/ratchet-relay/ratchet-server:v0.1.0 ] && ok "nodes run the release image of server_version" || fail "images: $before"
	[ "$(json_get "$before" 'all(t == c["certificate_expiry"]["node/" + k] for k, t in c["node_certificate_expiry"].items()) and len(c["node_certificate_expiry"]) == 4')" = True ] &&
		ok "node_certificate_expiry gives each node its certificate's end date" || fail "node_certificate_expiry: $before"

	# A rolling upgrade: ratchet-0 first, then the cluster's version for the rest. Each step
	# replaces only the instances whose version changed, and each keeps its address and its data.
	local v2=0.1.1 mid
	apply -var "ratchet_0_version=$v2" || return 1
	mid=$(tf output -json cluster)
	replaced_only "$before" "$mid" ratchet-0 && ok "a node's own version replaces that node alone" || fail "after ratchet-0's version: $before => $mid"
	apply -var "server_version=$v2" -var "ratchet_0_version=$v2" || return 1
	after=$(tf output -json cluster)
	replaced_only "$mid" "$after" ratchet-1 ratchet-2 replica-0 && ok "the cluster's version replaces the other nodes" || fail "after the cluster's version: $mid => $after"
	apply -var "server_version=$v2" || return 1
	replaced_only "$after" "$(tf output -json cluster)" && ok "dropping a node's version that equals the cluster's changes nothing" || fail "dropping ratchet-0's version replaced a node"
	check_monitoring "$(tf output -json cluster)" ratchet-0 ratchet-1 ratchet-2

	# Monitoring turned on for the node held back: that node alone is replaced.
	before=$(tf output -json cluster)
	apply -var "server_version=$v2" -var replica_monitoring=true || return 1
	after=$(tf output -json cluster)
	replaced_only "$before" "$after" replica-0 && ok "turning on a held-back node's monitoring replaces that node alone" || fail "after replica-0's monitoring: $before => $after"
	check_monitoring "$after" ratchet-0 ratchet-1 ratchet-2 replica-0

	destroy_nodes -var "server_version=$v2" -var replica_monitoring=true || return 1
}

# restore: a standalone node's data volume restored from a snapshot of it.
test_restore() {
	start restore || return 1
	apply || return 1
	local before after v1 v2 snap
	before=$(tf output -json node)
	v1=$(json_get "$before" 'c["data_volume_ids"]["solo"]')
	[ "$(json_get "$(moto volume "$v1")" 'c["tags"].get("ratchet:volume")')" = data ] &&
		ok "the data volume is tagged ratchet:volume = data, for the backup policy" || fail "data volume tags: $(moto volume "$v1")"

	snap=$(moto snapshot "$v1") || return 1
	apply -var "restore_snapshot_id=$snap" || return 1
	after=$(tf output -json node)
	v2=$(json_get "$after" 'c["data_volume_ids"]["solo"]')
	[ "$v2" != "$v1" ] && [ "$(json_get "$(moto volume "$v2")" 'c["snapshot_id"]')" = "$snap" ] &&
		ok "the restore makes a new data volume from the snapshot" || fail "after the restore: $v1 => $v2, $(moto volume "$v2")"
	[ "$(json_get "$before" 'c["instance_ids"]["solo"]')" != "$(json_get "$after" 'c["instance_ids"]["solo"]')" ] &&
		[ "$(json_get "$before" 'c["private_ips"]["solo"]')" = "$(json_get "$after" 'c["private_ips"]["solo"]')" ] &&
		ok "the restore replaces the instance, and the node keeps its address" || fail "after the restore: $before => $after"
	grep -qvxF "$snap" <<<"$(moto snapshots "$v1")" &&
		ok "the replaced volume left its final snapshot" || fail "snapshots of $v1: $(moto snapshots "$v1" | tr '\n' ' ')"

	# Dropping restore_snapshot_id once applied changes nothing.
	plan_changes_only -- \
		'module.solo.module.security_groups.aws_vpc_security_group_ingress_rule.peers'
	destroy_nodes || return 1
}

command -v terraform >/dev/null || { echo "terraform not found" >&2; exit 2; }
command -v openssl >/dev/null || { echo "openssl not found" >&2; exit 2; }
moto reset || { echo "moto does not answer at $MOTO_ENDPOINT" >&2; exit 2; }
terraform version | head -1

for t in ${TESTS:-test_pki_generated test_pki_brought_ca test_pki_offline test_wiring test_ec2_cluster test_restore}; do
	if ! "$t"; then
		fail "$t stopped early"
	fi
done

FINISHED=1
if [ "$FAILED" = 0 ]; then
	echo "All integration checks passed."
else
	echo "Integration checks FAILED."
	exit 1
fi
