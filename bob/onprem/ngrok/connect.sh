set -e
crc() {
	local token=$1
	local domain=${domain:-"https://crc.ngrok.app"}
	oc login $domain --token=$token --insecure-skip-tls-verify=true
}

$@
