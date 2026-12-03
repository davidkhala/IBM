set -e

# Deploy a Samba AD DC inside OpenShift (CRC) as the "ad" LDAPS backend for BobIdp (simulates Microsoft AD).
# Usage: ./ldap.sh <function> [args]
#   ./ldap.sh deploy                           # certificates + image build + deployment + directory init + create the Secrets bobctl needs
#   ./ldap.sh addUser <uid> <mail>             # password is entered interactively at the prompt (must satisfy AD complexity rules)
#   ./ldap.sh deleteUser <uid>                 # asks for confirmation; Administrator, Guest, krbtgt and bob-svc are refused
#   ./ldap.sh status | listUsers | idpInject [config file] | image | uninstall
#
# LDAPS address: ldaps://samba-ad.ibm-bob.svc.cluster.local:636  (matches the certificate SAN;
# if you change the Service name or namespace, also change the dnsNames in certs, the Service in workload, listUsers, and _idpItem)
#
# Differences from 389ds/ldap.sh:
#   - There is no official Samba DC image, so the image is built in-cluster from ./Dockerfile (BuildConfig, binary build).
#   - samba-tool provision needs root, so the ServiceAccount is granted the anyuid SCC.
#   - security.NTACL xattrs are refused on the PVC, so entrypoint.sh stores ACLs in a tdb file (posix:eadb).
#   - Plain LDAP (389) refuses simple binds ("Transport encryption required"); only LDAPS works for Keycloak.

REALM=${REALM:-CORP.EXAMPLE.COM}
DOMAIN=${DOMAIN:-${REALM%%.*}}
# dc=corp,dc=example,dc=com derived from the realm
BASE_DN=${BASE_DN:-dc=$(echo "$REALM" | tr 'A-Z' 'a-z' | sed 's/\./,dc=/g')}
STORAGE=${STORAGE:-2Gi}
IMAGE=image-registry.openshift-image-registry.svc:5000/ibm-bob/samba-ad-dc:latest
HERE="$(cd "$(dirname "$0")" && pwd)"
# Name of this LDAP provider in BobIdp (Keycloak component display name; do not change after the initial configuration)
IDP_NAME="samba-ad"
IDP_CONFIG=${IDP_CONFIG:-$HERE/../../config/config-idp.yaml}
# Secret names referenced by bobctl configure-idp; must match config-idp.yaml.
# Different defaults from 389ds (corp-ldap-*), so both providers can coexist.
BIND_SECRET=${BIND_SECRET:-samba-ldap-bind}
CA_SECRET=${CA_SECRET:-samba-ldap-ca}
BIND_DN="CN=bob-svc,CN=Users,${BASE_DN}"

# Issue with cert-manager: self-signed CA -> CA Issuer -> server certificate (Secret samba-ad-tls: tls.crt/tls.key/ca.crt)
certs() {
	oc apply -n ibm-bob -f - <<EOF
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
  name: samba-ad-selfsigned
spec:
  selfSigned: {}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: samba-ad-ca
spec:
  isCA: true
  commonName: samba-ad-ca
  secretName: samba-ad-ca
  duration: 87600h
  privateKey:
    algorithm: RSA
    size: 2048
  issuerRef:
    name: samba-ad-selfsigned
    kind: Issuer
---
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
  name: samba-ad-ca-issuer
spec:
  ca:
    secretName: samba-ad-ca
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: samba-ad-tls
spec:
  commonName: samba-ad.ibm-bob.svc.cluster.local
  dnsNames:
    - samba-ad.ibm-bob.svc.cluster.local
    - samba-ad.ibm-bob.svc
    - samba-ad
  secretName: samba-ad-tls
  duration: 8760h
  renewBefore: 720h
  privateKey:
    algorithm: RSA
    size: 2048
  usages:
    - digital signature
    - key encipherment
    - server auth
  issuerRef:
    name: samba-ad-ca-issuer
    kind: Issuer
EOF
	oc wait -n ibm-bob --for=condition=Ready certificate/samba-ad-ca certificate/samba-ad-tls --timeout=120s
}

# Administrator password; generated only if it does not already exist.
# The "Aa1-" prefix guarantees the AD complexity rule (upper + lower + digit) is met.
# It is only used by the first start (provision); changing the Secret later does not change the password.
adminSecret() {
	if oc get secret samba-ad-admin -n ibm-bob >/dev/null 2>&1; then
		echo "# secret samba-ad-admin exists, skip"
		return
	fi
	oc create secret generic samba-ad-admin -n ibm-bob --from-literal=password="Aa1-$(openssl rand -hex 16)"
}

# Build the image in-cluster (binary build from this directory). Skipped if the image already exists; FORCE=1 rebuilds.
image() {
	oc apply -n ibm-bob -f - <<EOF
apiVersion: image.openshift.io/v1
kind: ImageStream
metadata:
  name: samba-ad-dc
---
apiVersion: build.openshift.io/v1
kind: BuildConfig
metadata:
  name: samba-ad-dc
spec:
  source:
    type: Binary
  strategy:
    type: Docker
    dockerStrategy: {}
  output:
    to:
      kind: ImageStreamTag
      name: samba-ad-dc:latest
EOF
	if [ -z "$FORCE" ] && oc get istag samba-ad-dc:latest -n ibm-bob >/dev/null 2>&1; then
		echo "# image samba-ad-dc:latest exists, skip build (FORCE=1 to rebuild)"
		return
	fi
	oc start-build samba-ad-dc -n ibm-bob --from-dir="$HERE" --follow
}

# One PVC, mounted twice with subPath: /etc/samba (smb.conf) and /var/lib/samba (databases, sysvol, eadb.tdb).
# The TLS Secret is mounted at /tls; entrypoint.sh enables LDAPS when it finds tls.crt/tls.key/ca.crt there.
workload() {
	oc create sa samba-ad -n ibm-bob --dry-run=client -o yaml | oc apply -n ibm-bob -f -
	oc adm policy add-scc-to-user anyuid -z samba-ad -n ibm-bob
	oc apply -n ibm-bob -f - <<EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: samba-ad-data
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: ${STORAGE}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: samba-ad
  labels:
    app: samba-ad
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: samba-ad
  template:
    metadata:
      labels:
        app: samba-ad
    spec:
      serviceAccountName: samba-ad
      # Samba stores the DC name in its database; keep it fixed
      hostname: dc1
      containers:
        - name: samba
          image: ${IMAGE}
          env:
            - name: REALM
              value: ${REALM}
            - name: DOMAIN
              value: ${DOMAIN}
            - name: ADMIN_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: samba-ad-admin
                  key: password
          ports:
            - name: ldap
              containerPort: 389
            - name: ldaps
              containerPort: 636
          # samba listens only after the first-start provisioning has finished
          readinessProbe:
            tcpSocket:
              port: ldaps
            initialDelaySeconds: 20
            periodSeconds: 10
          livenessProbe:
            tcpSocket:
              port: ldaps
            initialDelaySeconds: 240
            periodSeconds: 30
            failureThreshold: 5
          volumeMounts:
            - name: data
              mountPath: /etc/samba
              subPath: etc
            - name: data
              mountPath: /var/lib/samba
              subPath: var
            - name: tls
              mountPath: /tls
              readOnly: true
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: samba-ad-data
        - name: tls
          secret:
            secretName: samba-ad-tls
            # Samba rejects a private key whose mode is not exactly 0600 (CVE-2013-4476 check); 0600 = 384 in YAML/JSON
            defaultMode: 384
            items:
              - key: tls.key
                path: tls.key
              - key: tls.crt
                path: tls.crt
              - key: ca.crt
                path: ca.crt
---
apiVersion: v1
kind: Service
metadata:
  name: samba-ad
spec:
  selector:
    app: samba-ad
  ports:
    - name: ldaps
      port: 636
      targetPort: ldaps
    - name: ldap
      port: 389
      targetPort: ldap
EOF
	oc rollout status deploy/samba-ad -n ibm-bob --timeout=600s
	waitReady
}

# Ready only means that port 636 is open; confirm the directory really answers before continuing
waitReady() {
	local i
	for i in $(seq 1 30); do
		if oc exec -n ibm-bob deploy/samba-ad -c samba -- samba-tool user list >/dev/null 2>&1; then
			return
		fi
		sleep 2
	done
	echo "# samba did not become ready within 60 seconds; check: oc logs -n ibm-bob deploy/samba-ad" >&2
	return 1
}

# Run a command inside the samba-ad pod (stdin is passed through)
_exec() {
	oc exec -i -n ibm-bob deploy/samba-ad -c samba -- "$@"
}

_exists() {
	_exec samba-tool user show "$1" >/dev/null 2>&1
}

# Domain-wide password policy + bind account; safe to run repeatedly
initDirectory() {
	# Test environment: passwords never expire (default is 42 days, after which bob-svc and every user would fail to bind)
	_exec samba-tool domain passwordsettings set --max-pwd-age=0
	bindAccount
}

# bob-svc: random password, written to Secret ${BIND_SECRET} (key=password)
bindAccount() {
	if oc get secret $BIND_SECRET -n ibm-bob >/dev/null 2>&1; then
		echo "# secret ${BIND_SECRET} exists, skip bind account"
		return
	fi
	local pw
	pw="Aa1-$(openssl rand -hex 16)"
	if _exists bob-svc; then
		_exec samba-tool user setpassword bob-svc --newpassword="$pw"
	else
		_exec samba-tool user create bob-svc "$pw" --description="Bob IdP bind account"
	fi
	# No ACI is needed (unlike 389ds): authenticated AD users can read the directory by default
	oc create secret generic $BIND_SECRET -n ibm-bob --from-literal=password="$pw"
}

# bobctl's ldapsCACertSecret (key=ca.crt)
caSecret() {
	if oc get secret $CA_SECRET -n ibm-bob >/dev/null 2>&1; then
		echo "# secret ${CA_SECRET} exists, skip"
		return
	fi
	oc get secret samba-ad-ca -n ibm-bob -o jsonpath='{.data.tls\.crt}' | base64 -d >/tmp/samba-ad-ca.crt
	oc create secret generic $CA_SECRET -n ibm-bob --from-file=ca.crt=/tmp/samba-ad-ca.crt
	rm -f /tmp/samba-ad-ca.crt
}

addUser() {
	# Interactive password capture
	local uid=$1 mail=$2 pw
	if [ -z "$uid" ] || [ -z "$mail" ]; then
		echo "usage: $0 addUser <uid> <mail>" >&2
		return 1
	fi
	if _exists "$uid"; then
		echo "# user ${uid} exists, skip"
		return
	fi
	if [ ! -t 0 ]; then
		echo "# addUser must be run in an interactive terminal so the password can be entered" >&2
		return 1
	fi
	read -rsp "Password for ${uid}: " pw
	echo
	if [ -z "$pw" ]; then
		echo "# password must not be empty" >&2
		return 1
	fi
	# The password goes through stdin, not through the local command line
	printf '%s\n' "$pw" | _exec sh -c \
		'IFS= read -r pw; exec samba-tool user create "$1" "$pw" --mail-address="$2" --given-name="$1" --surname="$1"' _ "$uid" "$mail"
}

# Delete a user from the directory. Built-in accounts and the bind account bob-svc are refused.
# This only removes the AD account; it does not touch the copy that was already synced into Keycloak/Bob.
deleteUser() {
	local uid=$1 answer
	if [ -z "$uid" ]; then
		echo "usage: $0 deleteUser <uid>" >&2
		return 1
	fi
	case "$uid" in
	Administrator | Guest | krbtgt | bob-svc)
		echo "# refusing to delete protected account ${uid}" >&2
		return 1
		;;
	esac
	if ! _exists "$uid"; then
		echo "# user ${uid} does not exist, skip"
		return
	fi
	if [ -t 0 ]; then
		read -rp "Delete user ${uid}? [y/N] " answer
		case "$answer" in
		y | Y) ;;
		*)
			echo "# cancelled"
			return 1
			;;
		esac
	fi
	_exec samba-tool user delete "$uid"
}

deploy() {
	certs
	adminSecret
	image
	workload
	initDirectory
	caSecret
	idpInject
}

# List the users that have a mail address (uid, mail). Uses LDAPS via the Service hostname (validating the certificate SAN) and binds as bob-svc,
# the same access path as Keycloak, so this also fails if the certificate or bind account has a problem.
listUsers() {
	local pw
	pw=$(oc get secret $BIND_SECRET -n ibm-bob -o jsonpath='{.data.password}' | base64 -d)
	oc exec -n ibm-bob deploy/samba-ad -c samba -- env LDAPTLS_CACERT=/tls/ca.crt LDAPTLS_REQCERT=demand \
		ldapsearch -LLL -H "ldaps://samba-ad.ibm-bob.svc.cluster.local:636" -D "$BIND_DN" -w "$pw" \
		-b "CN=Users,${BASE_DN}" -s one "(mail=*)" sAMAccountName mail
}

# Test TCP connectivity from the Keycloak pod to the Samba LDAPS port (verifies Service DNS resolution and network policy)
testFromKeycloak() {
	oc exec -n ibm-bob bob-keycloak-0 -c keycloak -- bash -c \
		'timeout 5 bash -c "echo > /dev/tcp/samba-ad.ibm-bob.svc.cluster.local/636"' &&
		echo "# reachable from keycloak" || { echo "# unreachable from keycloak" >&2; return 1; }
}

# The list item to add to ldaps ("- " indented by 2 spaces, fields indented by 4 spaces, consistent with how configure-idp.sh parses it)
# customUserSearchFilter (mail=*) keeps built-in accounts (Administrator, Guest, krbtgt, bob-svc) out of Keycloak.
_idpItem() {
	cat <<EOF
  - name: ${IDP_NAME}
    vendor: ad
    connectionUrl: ldaps://samba-ad.ibm-bob.svc.cluster.local:636
    usersDn: CN=Users,${BASE_DN}
    usernameLDAPAttribute: sAMAccountName
    rdnLDAPAttribute: cn
    uuidLDAPAttribute: objectGUID
    userObjectClasses: person,organizationalPerson,user
    customUserSearchFilter: "(mail=*)"
    bindDn: ${BIND_DN}
    bindPasswordSecret:
      name: ${BIND_SECRET}
      key: password
    ldapsCACertSecret:
      name: ${CA_SECRET}
      key: ca.crt
    useTruststoreSpi: always
    userSync:
      enabled: true
    userAttributeMappings:
      - ldapAttribute: mail
        userModelAttribute: email
      - ldapAttribute: givenName
        userModelAttribute: firstName
      - ldapAttribute: sn
        userModelAttribute: lastName
EOF
}

# Only append one list item to ldaps in config-idp.yaml, leaving everything else untouched (template, comments, other items).
#   - An item named ${IDP_NAME} already exists:           skip
#   - No top-level ldaps: (still commented out):          exit with an error. Uncommenting is a manual task; the script does not do it
#   - No real list items under top-level ldaps::          the new item goes right after ldaps:, and the reference comment block follows it
#   - Real list items already exist under top-level ldaps: the new item is appended after the last item
# The new item must come before the reference comment block: configure-idp.sh treats a non-empty line at column 0 (including # comments) as the end of the ldaps block.
idpInject() {
	local file=${1:-$IDP_CONFIG} tmp
	if [ ! -f "$file" ]; then
		echo "# $file not found" >&2
		return 1
	fi
	if grep -qE "^  - name: ${IDP_NAME}[[:space:]]*$" "$file"; then
		echo "# ldaps item '${IDP_NAME}' exists in $file, skip"
		return
	fi
	if ! grep -qE '^ldaps:[[:space:]]*(#.*)?$' "$file"; then
		echo "# $file has no top-level 'ldaps:' (commented out?); uncomment it manually first, then re-run" >&2
		return 1
	fi
	tmp=$(mktemp)
	# Approach: the new item goes right after "ldaps:", and the reference comment block after it is left as is.
	# If ldaps already has real list items ("  - "), insert after the end of the last item so the items stay contiguous.
	ITEM="$(_idpItem)" awk '
		{ l[NR] = $0 }
		END {
			start = 0
			for (i = 1; i <= NR; i++) if (l[i] ~ /^ldaps:[ \t]*(#.*)?$/) { start = i; break }
			last = start
			for (i = start + 1; i <= NR; i++) {
				if (l[i] ~ /^[^ \t#]/) break
				if (l[i] ~ /^[ \t]/ && l[i] !~ /^[ \t]*(#.*)?$/) last = i
			}
			for (i = 1; i <= last; i++) print l[i]
			print ENVIRON["ITEM"]
			for (i = last + 1; i <= NR; i++) print l[i]
		}' "$file" >"$tmp"
	echo "# $file: appending ldaps item '${IDP_NAME}', changes:"
	diff -u "$file" "$tmp" || true
	cat "$tmp" >"$file"
	rm -f "$tmp"
}

status() {
	oc get pods,svc,pvc,certificate -n ibm-bob -l 'app=samba-ad' 2>&1
	oc get certificate,secret -n ibm-bob | grep -E "samba-ad|${BIND_SECRET}|${CA_SECRET}"
}

uninstall() {
	oc delete deploy/samba-ad svc/samba-ad -n ibm-bob --ignore-not-found
	oc delete certificate samba-ad-tls samba-ad-ca -n ibm-bob --ignore-not-found
	oc delete issuer samba-ad-ca-issuer samba-ad-selfsigned -n ibm-bob --ignore-not-found
	oc delete secret samba-ad-tls samba-ad-ca samba-ad-admin $BIND_SECRET $CA_SECRET -n ibm-bob --ignore-not-found
	oc delete bc/samba-ad-dc is/samba-ad-dc -n ibm-bob --ignore-not-found
	oc adm policy remove-scc-from-user anyuid -z samba-ad -n ibm-bob || true
	oc delete sa samba-ad -n ibm-bob --ignore-not-found
	echo "# To remove PVC samba-ad-data completely, run \`oc delete pvc samba-ad-data -n ibm-bob\`"
}

$@
