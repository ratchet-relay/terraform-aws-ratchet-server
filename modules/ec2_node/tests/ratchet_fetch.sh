#!/usr/bin/env bash
# ok and fail always succeed, so `test && ok || fail` is a plain if-then-else here.
# shellcheck disable=SC2015

# What ratchet-fetch does on a node: run it, as the bootstrap installs it, in an Amazon Linux 2023
# container as root, with a stand-in for the aws CLI that reads each secret from /secrets.
#
#   modules/ec2_node/tests/ratchet_fetch.sh BOOTSTRAP
#
# BOOTSTRAP is the bootstrap rendered with a monitor client:
#   terraform -chdir=modules/ec2_node/tests/bootstrap apply -auto-approve -var monitor=true
#   terraform -chdir=modules/ec2_node/tests/bootstrap output -raw script >bootstrap.sh
#
# This file runs twice: on the host, where it takes ratchet-fetch out of BOOTSTRAP, and in the
# container (--inside), where it receives that and itself on stdin.
set -euo pipefail

IMAGE=${AL2023_IMAGE:-public.ecr.aws/amazonlinux/amazonlinux:2023}
E=/etc/ratchet

outside() {
	local install
	install=$(sed -n "/^cat >\/usr\/local\/sbin\/ratchet-fetch <<'FETCH'\$/,/^chmod 0700 \/usr\/local\/sbin\/ratchet-fetch\$/p" "$1")
	if ! grep -qF 'monitor/key.pem' <<<"$install"; then
		echo "no ratchet-fetch with a monitor client in $1" >&2
		exit 2
	fi
	{
		printf 'install_fetch() {\n%s\n}\n' "$install"
		cat "${BASH_SOURCE[0]}"
	} | docker run -i --rm "$IMAGE" bash -s -- --inside
}

FAILED=0
ok() { echo "  ok    $*"; }
fail() {
	echo "  FAIL  $*"
	FAILED=1
}

# put NAME TEXT: the secret whose ARN ends in NAME holds TEXT.
put() { printf '%s\n' "$2" >"/secrets/$1"; }
fetch() { /usr/local/sbin/ratchet-fetch; }
# Name, inode and modification time of every file: a file that was replaced changes its inode.
# The files are one folder down; the container has no find.
snapshot() { stat -c '%n %i %Y' "$E"/*/*; }

inside() {
	install_fetch
	install -d /secrets
	cat >/usr/local/bin/aws <<'AWS'
#!/bin/bash
# As ratchet-fetch calls it: aws secretsmanager get-secret-value ... --secret-id ARN ...
while [ $# -gt 0 ]; do
	if [ "$1" = --secret-id ]; then
		id=$2
	fi
	shift
done
cat "/secrets/${id##*/}"
AWS
	chmod 0755 /usr/local/bin/aws

	# The ARNs of modules/ec2_node/tests/bootstrap end in these names.
	put cert-AAAAAA "node cert 1"
	put key-BBBBBB "node key 1"
	head -c 32 /dev/urandom | base64 >/secrets/kek-CCCCCC
	put cert-DDDDDD "nodes ca 1"
	put cert-EEEEEE "clients ca 1"
	put cert-FFFFFF "monitor cert 1"
	put key-GGGGGG "monitor key 1"

	local got want before kek
	echo "== ratchet-fetch ($IMAGE)"
	got=$(fetch)
	want=$(printf '%s\n' "$E/tls/server.pem" "$E/tls/server.key" "$E/tls/nodes-ca.pem" \
		"$E/tls/clients-ca.pem" "$E/monitor/cert.pem" "$E/monitor/key.pem" "$E/keys/kek.bin")
	[ "$got" = "$want" ] && ok "the first run writes and prints every file" || fail "the first run printed: $got"
	[ "$(stat -c '%u %a' "$E/tls/server.pem")" = "10001 644" ] &&
		[ "$(stat -c '%u %a' "$E/tls/server.key")" = "10001 600" ] &&
		[ "$(stat -c '%u %a %s' "$E/keys/kek.bin")" = "10001 600 32" ] &&
		ok "the files belong to UID 10001, keys 0600, the KEK 32 bytes" || fail "modes: $(stat -c '%n %u %a %s' "$E"/*/*)"

	before=$(snapshot)
	sleep 1
	got=$(fetch)
	[ -z "$got" ] && [ "$(snapshot)" = "$before" ] && ok "with nothing new, no file is replaced and nothing is printed" ||
		fail "with nothing new, it printed '$got' or replaced: $(comm -3 <(echo "$before") <(snapshot))"

	put cert-AAAAAA "node cert 2"
	got=$(fetch)
	[ "$got" = "$E/tls/server.pem" ] && grep -qx "node cert 2" "$E/tls/server.pem" &&
		[ "$(stat -c '%u %a' "$E/tls/server.pem")" = "10001 644" ] &&
		ok "a renewed certificate alone is replaced and printed" || fail "after a renewal it printed: $got"

	kek=$(sha256sum <"$E/keys/kek.bin")
	head -c 32 /dev/urandom | base64 >/secrets/kek-CCCCCC
	got=$(fetch)
	[ -z "$got" ] && [ "$(sha256sum <"$E/keys/kek.bin")" = "$kek" ] && ok "the KEK is never fetched again" ||
		fail "a new KEK secret changed the node: printed '$got'"

	put cert-AAAAAA "node cert 3"
	: >/secrets/key-BBBBBB
	before=$(snapshot)
	if fetch >/dev/null 2>&1; then
		fail "an empty secret did not fail the run"
	else
		ok "an empty secret fails the run"
	fi
	[ "$(snapshot)" = "$before" ] && ! compgen -G "$E/*/*.new" >/dev/null &&
		ok "a failed run replaces no file, not even the new certificate, and leaves no file behind" ||
		fail "a failed run changed: $(comm -3 <(echo "$before") <(snapshot))"

	if [ "$FAILED" = 0 ]; then
		echo "All ratchet-fetch checks passed."
	else
		echo "ratchet-fetch checks FAILED."
		exit 1
	fi
}

if [ "${1:-}" = --inside ]; then
	inside
else
	outside "${1:?usage: $0 BOOTSTRAP}"
fi
