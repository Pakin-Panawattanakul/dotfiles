#!/bin/sh
# fingerprint-patch.sh — install Validity fingerprint support on Debian without
# adding an Ubuntu PPA, and manage its suspend/resume unit.
# The three .debs come from the uunicorn PPA (Noble builds, the newest published)
# and are installed locally, so no Ubuntu repo ever gets added to apt.
#
# These are Ubuntu packages on Debian: they are not in Debian's repos and can
# break on library upgrades. Re-run `install` to reinstall them.
#
# The custom resume unit restarts open-fprintd and python3-validity after
# suspend/hibernate. The package's own resume service only calls the D-Bus
# Resume() method, which isn't enough to recover the sensor on some setups.
# `install` only writes it; use `enable` to activate it.
#
# After install + enable, as your normal user, run:
#   fprintd-enroll
#   sudo pam-auth-update

set -eu

PROG=$(basename "$0")
BASE=https://launchpad.net/~uunicorn/+archive/ubuntu/open-fprintd/+files
RESUME_UNIT=/etc/systemd/system/fingerprint-resume.service
PKGS="
python3-validity_0.15~ppa2_all.deb
open-fprintd_0.7~ppa2_all.deb
fprintd-clients_1.90.1-1ubuntu5_amd64.deb
"

die() {
	echo "$PROG: $*" >&2
	exit 1
}

need_root() {
	[ "$(id -u)" -eq 0 ] || die "must be run as root (use sudo)"
}

usage() {
	cat <<EOF
Usage: $PROG <command>

Commands:
  install   (default) download the .debs, install packages, write $RESUME_UNIT
  enable    enable the resume unit (enable the suspend fix)
  disable   disable the resume unit (fall back to the stock resume service)
  remove    disable + delete the resume unit (packages stay installed)
  status    show unit/service state

Run install / enable / disable / remove with sudo.
EOF
}

do_install() {
	need_root
	command -v curl >/dev/null 2>&1 || die "curl is required (sudo apt install curl)"

	tmp=$(mktemp -d)
	trap 'rm -rf "$tmp"' EXIT

	echo "downloading .debs to $tmp"
	for f in $PKGS; do
		curl -fsSL -o "$tmp/$f" "$BASE/$f"
	done

	echo "removing Debian's fprintd"
	apt-get remove -y fprintd

	echo "refreshing package lists"
	apt-get update

	echo "installing packages"
	# dpkg may report dependency errors; apt -f install resolves them afterwards.
	dpkg -i "$tmp"/*.deb || true
	apt-get -f install -y

	echo "writing resume unit"
	cat > "$RESUME_UNIT" <<'EOF'
[Unit]
Description=Restart fingerprint services after suspend
After=suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target

[Service]
Type=oneshot
ExecStart=/usr/bin/systemctl restart open-fprintd.service python3-validity.service

[Install]
WantedBy=suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target
EOF
	chmod 644 "$RESUME_UNIT"
	systemctl daemon-reload

	echo "installed $RESUME_UNIT (not enabled yet — run '$PROG enable' to activate)"
	echo
	echo "as your normal user, run:"
	echo "  fprintd-enroll"
	echo "  sudo pam-auth-update"
}

do_enable() {
	need_root
	systemctl enable fingerprint-resume.service
	echo "enabled fingerprint-resume.service"
}

do_disable() {
	need_root
	systemctl disable fingerprint-resume.service
	echo "disabled fingerprint-resume.service (stock resume hooks still active)"
}

do_remove() {
	need_root
	systemctl disable --now fingerprint-resume.service >/dev/null 2>&1 || true
	rm -f "$RESUME_UNIT"
	systemctl daemon-reload
	echo "removed $RESUME_UNIT (packages left installed)"
}

do_status() {
	resume=$(systemctl is-enabled fingerprint-resume.service 2>/dev/null) || resume=not-found
	daemon=$(systemctl is-active open-fprintd.service 2>/dev/null) || daemon=inactive
	driver=$(systemctl is-active python3-validity.service 2>/dev/null) || driver=inactive
	suspend_hook=$(systemctl is-enabled open-fprintd-suspend.service 2>/dev/null) || suspend_hook=not-found
	resume_hook=$(systemctl is-enabled open-fprintd-resume.service 2>/dev/null) || resume_hook=not-found

	echo "fingerprint-resume.service: $resume"
	echo "open-fprintd.service:       $daemon"
	echo "python3-validity.service:   $driver"
	echo "stock hooks:"
	echo "  open-fprintd-suspend.service: $suspend_hook"
	echo "  open-fprintd-resume.service:  $resume_hook"
}

case "${1:-install}" in
install) do_install ;;
enable) do_enable ;;
disable) do_disable ;;
remove | uninstall) do_remove ;;
status) do_status ;;
-h | --help | help) usage ;;
*)
	usage
	exit 1
	;;
esac
