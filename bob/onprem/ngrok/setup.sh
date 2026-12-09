#!/usr/bin/env bash
set -e

HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
SERVICE="ngrok-bob.service"
UNIT_SRC="$HERE/$SERVICE"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNIT_DST="$UNIT_DIR/$SERVICE"
NGROK_CONFIG="$HERE/ngrok.yml"

if [ -z "${NGROK_AUTH_CONFIG:-}" ]; then
	if [ -f "$HOME/snap/ngrok/current/.config/ngrok/ngrok.yml" ]; then
		NGROK_AUTH_CONFIG="$HOME/snap/ngrok/current/.config/ngrok/ngrok.yml"
	elif [ -f "$HOME/.config/ngrok/ngrok.yml" ]; then
		NGROK_AUTH_CONFIG="$HOME/.config/ngrok/ngrok.yml"
	fi
fi

usage() {
	cat <<EOF
Usage: $(basename "$0") <command> [args...]

Commands:
  check      Validate ngrok configuration syntax
  install    Symlink unit into ~/.config/systemd/user, reload, and start service
  uninstall  Stop, disable, and remove symlinked user service unit
  start      Start $SERVICE (installs symlink if missing)
  stop       Stop $SERVICE
  restart    Validate config, reload systemd, and restart $SERVICE
  enable     Enable $SERVICE at user login
  disable    Disable $SERVICE at user login
  status     Show systemd service status and active ngrok tunnels
  logs       Show journalctl logs (defaults to -f; forwards extra args)
EOF
}

check() {
	local args=(--config "$NGROK_CONFIG")
	if [ -n "${NGROK_AUTH_CONFIG:-}" ] && [ -f "$NGROK_AUTH_CONFIG" ]; then
		args=(--config "$NGROK_AUTH_CONFIG" "${args[@]}")
	fi
	ngrok config check "${args[@]}"
}

install() {
	check
	mkdir -p "$UNIT_DIR"
	ln -sfn "$UNIT_SRC" "$UNIT_DST"
	systemctl --user daemon-reload
	systemctl --user restart "$SERVICE"
}
oc-login() {
	local token=$1 # get by `oc whoami -t`
	oc login --server=https://crc.ngrok.app --token=$token --insecure-skip-tls-verify=true
}
uninstall() {
	systemctl --user stop "$SERVICE" 2>/dev/null || true
	systemctl --user disable "$SERVICE" 2>/dev/null || true
	rm -f "$UNIT_DST"
	systemctl --user daemon-reload
}

start() {
	if [ ! -e "$UNIT_DST" ]; then
		install
	else
		systemctl --user start "$SERVICE"
	fi
}

stop() {
	systemctl --user stop "$SERVICE"
}

restart() {
	check
	systemctl --user daemon-reload
	systemctl --user restart "$SERVICE"
}

enable() {
	[ -e "$UNIT_DST" ] || install
	systemctl --user enable "$SERVICE"
}

disable() {
	systemctl --user disable "$SERVICE"
}

status() {
	systemctl --user status "$SERVICE" --no-pager -n 10 || true
	if curl -sf http://127.0.0.1:4040/api/tunnels >/dev/null 2>&1; then
		echo "--- active tunnels ---"
		curl -sf http://127.0.0.1:4040/api/tunnels | jq '.tunnels[] | {name, public_url, addr: .config.addr}'
	fi
}

logs() {
	if [ $# -eq 0 ]; then
		exec journalctl --user -u "$SERVICE" -f
	else
		exec journalctl --user -u "$SERVICE" "$@"
	fi
}

if [ $# -eq 0 ]; then
	usage >&2
	exit 1
fi

"$@"
