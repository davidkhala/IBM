# Minimal Samba AD DC image (Debian ships the AD DC role in the plain `samba` package; RHEL/UBI does not).
FROM docker.io/library/debian:bookworm-slim

RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      samba samba-ad-dc samba-ad-provision python3-samba winbind smbclient ldb-tools ldap-utils \
      attr krb5-user libnss-winbind openssl ca-certificates iproute2 procps \
 && rm -rf /var/lib/apt/lists/* /etc/samba/smb.conf

COPY --chmod=0755 entrypoint.sh /entrypoint.sh

EXPOSE 389 636 3268 3269 88 53
ENTRYPOINT ["/entrypoint.sh"]
