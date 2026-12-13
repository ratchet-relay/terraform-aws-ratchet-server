#!/usr/bin/env bash
# ok and fail always succeed, so `test && ok || fail` is a plain if-then-else here.
# shellcheck disable=SC2015

# What ratchet-cert-metric does on a node: run it, as the bootstrap installs it, in an Amazon
# Linux 2023 container as root, against an openssl s_server that asks for a client certificate as
# rrd does, with a stand-in for the aws CLI that records what it would publish.
#
#   modules/ec2_node/tests/cert_metric.sh BOOTSTRAP
#
# BOOTSTRAP is the bootstrap rendered with monitoring:
#   terraform -chdir=modules/ec2_node/tests/bootstrap apply -auto-approve -var monitoring=true
#   terraform -chdir=modules/ec2_node/tests/bootstrap output -raw script >bootstrap.sh
#
# This file runs twice: on the host, where it takes ratchet-cert-metric out of BOOTSTRAP, and in
# the container (--inside), where it receives that and itself on stdin.
set -euo pipefail

IMAGE=${AL2023_IMAGE:-public.ecr.aws/amazonlinux/amazonlinux:2023}
E=/etc/ratchet
T=/tmp/certs

outside() {
	local install
	install=$(sed -n "/^cat >\/usr\/local\/sbin\/ratchet-cert-metric <<'METRIC'\$/,/^chmod 0755 \/usr\/local\/sbin\/ratchet-cert-metric\$/p" "$1")
	if ! grep -qF 'put-metric-data' <<<"$install"; then
		echo "no ratchet-cert-metric in $1" >&2
		exit 2
	fi
	{
		printf 'install_metric() {\n%s\n}\n' "$install"
		cat "${BASH_SOURCE[0]}"
	} | docker run -i --rm "$IMAGE" bash -s -- --inside
}

FAILED=0
ok() { echo "  ok    $*"; }
fail() {
	echo "  FAIL  $*"
	FAILED=1
}

# ca NAME DAYS: a self-signed CA in $T/NAME.pem that ends in DAYS days.
ca() {
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$T/$1.key" \
		-out "$T/$1.pem" -subj "/CN=$1" -days "$2" \
		-addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign" 2>/dev/null
}

# leaf NAME DAYS: a server certificate in $T/NAME.pem, signed by the nodes CA, that ends in DAYS days.
leaf() {
	openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$T/$1.key" \
		-out "$T/$1.csr" -subj "/CN=ratchet-1.mq.internal" 2>/dev/null
	openssl x509 -req -in "$T/$1.csr" -CA "$T/nodes-ca.pem" -CAkey "$T/nodes-ca.key" \
		-out "$T/$1.pem" -days "$2" -set_serial "0x$(openssl rand -hex 8)" 2>/dev/null
}

SERVER=
# serve NAME: the listener on 7443 presents $T/NAME.pem and asks for a client certificate.
serve() {
	stop
	openssl s_server -quiet -accept 7443 -cert "$T/$1.pem" -key "$T/$1.key" \
		-Verify 1 -CAfile "$T/clients-ca.pem" </dev/null >/dev/null 2>&1 &
	SERVER=$!
	for _ in $(seq 1 50); do
		if (echo >/dev/tcp/127.0.0.1/7443) 2>/dev/null; then
			return
		fi
		sleep 0.1
	done
	echo "s_server did not start" >&2
	exit 2
}
stop() {
	if [ -n "$SERVER" ]; then
		kill "$SERVER" 2>/dev/null || true
		wait "$SERVER" 2>/dev/null || true
		SERVER=
	fi
}

# publish: run ratchet-cert-metric; the arguments it gave the aws CLI are in /tmp/aws.args.
publish() {
	rm -f /tmp/aws.args
	/usr/local/sbin/ratchet-cert-metric
}
# value: the --value it published.
value() { sed -n '/^--value$/{n;p;}' /tmp/aws.args; }
# near DAYS: the published value is within a tenth of a day of DAYS.
near() { awk -v v="$(value)" -v d="$1" 'BEGIN { exit !(v != "" && v - d < 0.1 && d - v < 0.1) }'; }

inside() {
	echo "== ratchet-cert-metric ($IMAGE)"
	dnf install -y -q openssl >/dev/null
	install_metric
	cat >/usr/local/bin/aws <<'AWS'
#!/bin/bash
printf '%s\n' "$@" >/tmp/aws.args
AWS
	chmod 0755 /usr/local/bin/aws
	trap stop EXIT

	mkdir -p "$T" "$E/tls"
	ca nodes-ca 365
	ca clients-ca 200
	leaf served 10
	cp "$T/nodes-ca.pem" "$T/clients-ca.pem" "$E/tls/"
	cp "$T/served.pem" "$E/tls/server.pem"
	serve served

	publish && ok "it publishes while the server asks for a client certificate" || fail "it failed against a server that asks for a client certificate"
	near 10 && ok "the value is the days left on the served certificate ($(value))" || fail "the value is $(value), not about 10"
	grep -qx 'Cluster=test,Node=ratchet-1' /tmp/aws.args && grep -qx Ratchet /tmp/aws.args &&
		grep -qx CertificateDaysLeft /tmp/aws.args && grep -qx us-east-1 /tmp/aws.args &&
		ok "in the Ratchet namespace, as CertificateDaysLeft, with the cluster and node" || fail "aws was called with: $(tr '\n' ' ' </tmp/aws.args)"

	# A renewed file is not what the server presents until it restarts.
	leaf renewed 300
	cp "$T/renewed.pem" "$E/tls/server.pem"
	publish && near 10 && ok "a renewed file does not count before the server presents it" || fail "with a renewed file, the value is $(value)"

	serve renewed
	publish && near 200 && ok "a CA that ends sooner than the served certificate gives its days ($(value))" || fail "with the client CA ending first, the value is $(value)"

	stop
	if publish 2>/dev/null; then
		fail "it succeeded with no server"
	else
		[ ! -e /tmp/aws.args ] && ok "with no server, it fails and publishes nothing" || fail "with no server, it published: $(tr '\n' ' ' </tmp/aws.args)"
	fi

	if [ "$FAILED" = 0 ]; then
		echo "All ratchet-cert-metric checks passed."
	else
		echo "ratchet-cert-metric checks FAILED."
		exit 1
	fi
}

if [ "${1:-}" = --inside ]; then
	inside
else
	outside "${1:?usage: $0 BOOTSTRAP}"
fi
