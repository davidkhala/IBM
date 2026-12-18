set -e

if [ -z "${IBM_ENTITLEMENT_KEY}" ]; then
	set +o history
	read -s -p "Enter IBM Entitlement Key: " IBM_ENTITLEMENT_KEY && export IBM_ENTITLEMENT_KEY
	set -o history
	echo # linebreak
fi

plan() {
	cd ibm-bob-install-*
	./bobctl generate-cluster-resources
	oc apply -f work/cluster-resources.yaml --force-conflicts --server-side
	./bobctl install --registry-creds "cp:${IBM_ENTITLEMENT_KEY}" --accept-license --model-config ../config/config-model-gateway.yaml --dry-run
	cd -
}
install() {
	cd ibm-bob-install-*
	./bobctl install --registry-creds "cp:${IBM_ENTITLEMENT_KEY}" --accept-license
	cd -
	oc rollout status deployment/ibm-bob-operator -n ibm-bob-operators
	oc wait --for=create bob/bob-cr -n ibm-bob --timeout=300s
	oc wait --for=condition=Available bob/bob-cr -n ibm-bob --timeout=3600s
	oc get bob bob-cr -n ibm-bob
}
# Rotate IBM_ENTITLEMENT_KEY: re-run helm upgrade (reuses existing values) so the
# ibm-entitlement-key pull secret is re-rendered in both namespaces, then verify and restart operator.
rotate() {
	local instance_ns=ibm-bob operator_ns=ibm-bob-operators secret=ibm-entitlement-key ns
	cd ibm-bob-install-*
	./bobctl install --registry-creds "cp:${IBM_ENTITLEMENT_KEY}" --accept-license
	cd -
	for ns in "$instance_ns" "$operator_ns"; do
		echo "Secret ${secret} in ${ns}:"
		oc get secret "$secret" -n "$ns" -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d | jq -r '.auths[].auth' | base64 -d | sed 's/:.*/:****/'
	done
	oc rollout restart deployment/ibm-bob-operator -n "$operator_ns"
	oc rollout status deployment/ibm-bob-operator -n "$operator_ns"
}

$@