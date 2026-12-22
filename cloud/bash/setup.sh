login() {
	# interactive
	ibmcloud login --sso -r $region
}
vpc() {
	# install VPC plugin
	ibmcloud plugin install vpc-infrastructure
}

$@
