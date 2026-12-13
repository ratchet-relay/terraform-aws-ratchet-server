#!/usr/bin/env bash
# Make the certificates that tests/plan.tftest.hcl gives to an offline CA. Only certificates are
# kept: the keys are thrown away. Run it from this folder to make them again.
set -euo pipefail

KEYS=$(mktemp -d)
trap 'rm -rf "$KEYS"' EXIT

# ca NAME CN PATHLEN [DIR]
ca() {
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$KEYS/$1.key" \
		-out "${4:-.}/$1.pem" -subj "/CN=$2" -days 36500 \
		-addext "basicConstraints=critical,CA:TRUE,pathlen:$3" \
		-addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
}

# sign OUT CA_PEM CA_KEY EXT...: sign a fresh key into $KEYS/OUT.pem, as rr_certgen does.
sign() {
	local out=$1 ca_pem=$2 ca_key=$3
	shift 3
	openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$KEYS/$out.key" \
		-out "$KEYS/$out.csr" -subj "/CN=$out" 2>/dev/null
	printf '%s\n' "$@" >"$KEYS/$out.ext"
	openssl x509 -req -in "$KEYS/$out.csr" -CA "$ca_pem" -CAkey "$ca_key" -out "$KEYS/$out.pem" \
		-days 36500 -extfile "$KEYS/$out.ext" -set_serial "0x$(openssl rand -hex 15)" 2>/dev/null
}

LEAF=("basicConstraints=critical,CA:FALSE" "keyUsage=critical,digitalSignature")
NODE=("${LEAF[@]}" "extendedKeyUsage=serverAuth,clientAuth" "subjectAltName=URI:spiffe://example.org/node/ratchet-0.mq.internal:7443")

ca nodes-ca "test node ca" 0
ca clients-ca "test client ca" 1
ca other-ca "test other ca" 0 "$KEYS"

sign node-ratchet-0 nodes-ca.pem "$KEYS/nodes-ca.key" "${NODE[@]}"
sign node-ratchet-0-other-ca "$KEYS/other-ca.pem" "$KEYS/other-ca.key" "${NODE[@]}"
cp "$KEYS/node-ratchet-0.pem" "$KEYS/node-ratchet-0-other-ca.pem" .

# A client certificate under an intermediate of the client CA, given with its chain.
sign intermediate clients-ca.pem "$KEYS/clients-ca.key" \
	"basicConstraints=critical,CA:TRUE,pathlen:0" "keyUsage=critical,keyCertSign,cRLSign"
sign monitor "$KEYS/intermediate.pem" "$KEYS/intermediate.key" "${LEAF[@]}" \
	"extendedKeyUsage=clientAuth" "subjectAltName=URI:spiffe://example.org/rr/monitor"
cat "$KEYS/monitor.pem" "$KEYS/intermediate.pem" >client-monitor-chain.pem
