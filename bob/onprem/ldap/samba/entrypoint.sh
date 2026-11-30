#!/bin/bash
# Provision a Samba AD DC on first start, then run samba in the foreground.
# Persistent state: /etc/samba and /var/lib/samba (mount volumes there).
# Env: REALM (CORP.EXAMPLE.COM)  DOMAIN (CORP)  ADMIN_PASSWORD (required on first start)
# Optional TLS: if /tls/tls.crt, /tls/tls.key, /tls/ca.crt exist they are used for LDAPS.
set -euo pipefail

REALM=${REALM:-CORP.EXAMPLE.COM}
DOMAIN=${DOMAIN:-CORP}

# A marker file (not sam.ldb) decides whether provisioning finished, so a half-provisioned volume is wiped and retried.
if [ ! -f /var/lib/samba/.provisioned ]; then
	: "${ADMIN_PASSWORD:?ADMIN_PASSWORD is required for the first start}"
	find /etc/samba /var/lib/samba -mindepth 1 -delete
	forwarder=$(awk '/^nameserver/ {print $2; exit}' /etc/resolv.conf)
	samba-tool domain provision \
		--use-rfc2307 \
		--realm="$REALM" --domain="$DOMAIN" \
		--server-role=dc --dns-backend=SAMBA_INTERNAL \
		--adminpass="$ADMIN_PASSWORD" \
		--option="dns forwarder = ${forwarder:-8.8.8.8}" \
		--option="posix:eadb = /var/lib/samba/eadb.tdb"
	touch /var/lib/samba/.provisioned
fi
# /etc/krb5.conf lives in the container filesystem, so restore it on every start
cp /var/lib/samba/private/krb5.conf /etc/krb5.conf

opts=()
if [ -f /tls/tls.crt ] && [ -f /tls/tls.key ] && [ -f /tls/ca.crt ]; then
	opts+=(--option="tls enabled = yes" --option="tls certfile = /tls/tls.crt"
		--option="tls keyfile = /tls/tls.key" --option="tls cafile = /tls/ca.crt")
fi

exec samba -i --debug-stdout "${opts[@]}"
