# Using Samba AD as the LDAPS backend (ad)

Samba AD DC simulates Microsoft Active Directory (`sAMAccountName`, `objectGUID`, `userPrincipalName`, Kerberos) inside the cluster. It uses the same flow as [`389ds`](../389ds/README.md), and both providers can coexist in `config-idp.yaml` (different names and Secrets).

LDAPS address (matches the certificate SAN):

```
ldaps://samba-ad.ibm-bob.svc.cluster.local:636
```

## Files

| File | Purpose |
| ---- | ------- |
| [`ldap.sh`](./ldap.sh) | Deploys and maintains Samba AD: certificates, image build, workload, bind account, Secrets, users, and writes to `config-idp.yaml` |
| [`Dockerfile`](./Dockerfile) | Debian bookworm + Samba AD DC packages (there is no official Samba DC image, and RHEL/UBI does not ship the DC role) |
| [`entrypoint.sh`](./entrypoint.sh) | Provisions the domain on first start, then runs `samba` in the foreground; enables LDAPS when `/tls` is mounted |

## Usage

```bash
./ldap.sh deploy                         # everything below, idempotent
./ldap.sh addUser alice alice@example.com   # password entered interactively, must meet AD complexity
./ldap.sh deleteUser alice                 # asks for confirmation; Administrator, Guest, krbtgt and bob-svc are refused
./ldap.sh status | listUsers | testFromKeycloak
./admin.sh configureIdp                # from the onprem directory, applies config-idp.yaml
./admin.sh idpStatus
```

`deploy` runs: `certs` (cert-manager CA + server cert `samba-ad-tls`), `adminSecret` (`samba-ad-admin`), `image` (in-cluster BuildConfig, `FORCE=1` rebuilds), `workload` (ServiceAccount with `anyuid`, PVC, Deployment, Service), `initDirectory` (no password expiry + bind account `bob-svc`, Secret `samba-ldap-bind`), `caSecret` (`samba-ldap-ca`), `idpInject` (appends the `samba-ad` item to `ldaps`).

The first start takes about 1 to 2 minutes (domain provisioning).

## Parameters

| Variable | Default | Description |
| -------- | ------- | ----------- |
| `REALM` | `CORP.EXAMPLE.COM` | Kerberos realm; fixed at first provision, do not change later |
| `DOMAIN` | first label of the realm | NetBIOS domain name |
| `BASE_DN` | derived from the realm (`dc=corp,dc=example,dc=com`) | Directory suffix |
| `STORAGE` | `2Gi` | PVC size |
| `BIND_SECRET` | `samba-ldap-bind` | Bind password Secret; must match `config-idp.yaml` |
| `CA_SECRET` | `samba-ldap-ca` | CA certificate Secret; must match `config-idp.yaml` |
| `IDP_CONFIG` | `../../config/config-idp.yaml` | File that `idpInject` edits |

Note that Bob logs in with the email address, so users' `mail` domain must be listed under `domains` in `config-idp.yaml` (`example.com` by default).

## Cleanup

```bash
./ldap.sh uninstall                       # Deployment, Service, certs, Secrets, BuildConfig/ImageStream, ServiceAccount; keeps the PVC
oc delete pvc samba-ad-data -n ibm-bob  # removes the directory data
```

## Notes

| Topic | Samba AD |
| ----- | -------- |
| Privileges | `samba-tool domain provision` needs root, so the ServiceAccount `samba-ad` is granted the `anyuid` SCC. `ibm-bob` only has Pod Security `warn`/`audit` labels, so the Pod is admitted with a warning |
| ACL storage | `security.NTACL` xattrs are refused on the PVC; `posix:eadb` stores ACLs in `/var/lib/samba/eadb.tdb` instead |
| Private key mode | Samba requires exactly `0600` on the TLS key; the Secret volume uses `defaultMode: 384` |
| Plain LDAP (389) | Simple binds are refused (`Transport encryption required`); Keycloak must use LDAPS |
| Users | `CN=Users,<base DN>`; there are no `ou=People` / `ou=ServiceAccounts` |
| Bind account | `CN=bob-svc,CN=Users,...`; no ACI is needed, authenticated users can read the directory |
| Password policy | Complexity is on (min 7 chars, 3 of 4 classes); `max-pwd-age` is set to 0 so passwords never expire |
| User filter | `customUserSearchFilter: "(mail=*)"` keeps Administrator, Guest, krbtgt and bob-svc out of Keycloak, so users must have a mail address (`addUser` always sets one) |




- Administrator password: `oc get secret samba-ad-admin -n ibm-bob -o jsonpath='{.data.password}' | base64 -d` (only used by the first provision).
- The DC hostname is fixed to `dc1` because Samba stores it in its database.
- This is a test-environment deployment: single replica, no backups, self-signed CA,
- DNS update warnings in the log (`samba_dnsupdate`) are harmless.
