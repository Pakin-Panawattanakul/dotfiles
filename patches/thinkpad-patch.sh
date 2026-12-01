#!/bin/sh
# thinkpad-patch.sh — max out the ThinkPad TrackPoint and keep it that way.
# Run as root:  sudo ./thinkpad-patch.sh
#
# What it does, in order:
#   1. Installs a udev rule (applies on boot / psmouse re-probe) and a resume
#      hook (applies after suspend), then reloads udev.
#   2. Writes the values to the current TrackPoint right now.
#   3. Installs msr-tools (rdmsr / wrmsr) if it isn't already installed.
#   4. Installs /usr/local/bin/throttlestop + a oneshot systemd unit, enables
#      the unit, and applies the BD PROCHOT fix now.
#
# The sysfs knobs reset to kernel defaults (sensitivity=200, speed=97) on boot
# and psmouse may re-probe on resume, hence the rule + hook. Both are 1-255;
# 255 is the max the kernel's u8 setter accepts.
#
# BD PROCHOT can force the CPU to its minimum frequency regardless of the
# governor. Clearing MSR 0x1FC bit 0 bypasses that signal — a thermal safety
# net, so only keep it if you're comfortable with that.
#
# To change the TrackPoint values, edit SENSITIVITY / SPEED below and re-run.

set -eu

SENSITIVITY=255
SPEED=255

RULE=/etc/udev/rules.d/99-trackpoint.rules
HOOK=/usr/lib/systemd/system-sleep/50-trackpoint
THROTTLE_BIN=/usr/local/bin/throttlestop
MSR_UNIT=/etc/systemd/system/throttlestop.service

die() {
	echo "thinkpad-patch.sh: $*" >&2
	exit 1
}

[ "$(id -u)" -eq 0 ] || die "must be run as root (use sudo)"

# --- 1. install the persistent config -------------------------------------
mkdir -p "$(dirname "$RULE")" "$(dirname "$HOOK")"

cat > "$RULE" <<EOF
# Installed by thinkpad-patch.sh. Regenerate by re-running it, not by editing here.
# TrackPoint sysfs knobs (1-255) reset on boot and on some resumes.
ACTION=="add", SUBSYSTEM=="serio", ATTR{sensitivity}="$SENSITIVITY", ATTR{speed}="$SPEED"
EOF
chmod 644 "$RULE"

cat > "$HOOK" <<EOF
#!/bin/sh
# Installed by thinkpad-patch.sh. psmouse may re-probe on resume and reset the
# TrackPoint knobs, so re-apply them (keep values in sync with $RULE).
[ "\${1:-}" = post ] || exit 0
for d in /sys/bus/serio/devices/*; do
	[ -e "\$d/sensitivity" ] && [ -e "\$d/speed" ] || continue
	printf '%s\n' '$SENSITIVITY' > "\$d/sensitivity"
	printf '%s\n' '$SPEED' > "\$d/speed"
done
EOF
chmod 755 "$HOOK"

udevadm control --reload
echo "installed $RULE and $HOOK"

# --- 2. apply now ---------------------------------------------------------
found=0
for d in /sys/bus/serio/devices/*; do
	[ -e "$d/sensitivity" ] && [ -e "$d/speed" ] || continue
	found=1
	printf '%s\n' "$SENSITIVITY" > "$d/sensitivity"
	printf '%s\n' "$SPEED" > "$d/speed"
	echo "set $(basename "$d"): sensitivity=$SENSITIVITY speed=$SPEED"
done
[ "$found" -eq 1 ] || die "no TrackPoint serio device found (is psmouse loaded?)"

# --- 3. msr-tools (rdmsr / wrmsr) -----------------------------------------
if ! dpkg-query -W -f='${Status}' msr-tools 2>/dev/null | grep -q 'install ok installed'; then
	echo "msr-tools not installed; installing..."
	apt-get update
	apt-get install -y msr-tools
fi

# --- 4. BD PROCHOT oneshot service ----------------------------------------
mkdir -p "$(dirname "$THROTTLE_BIN")" "$(dirname "$MSR_UNIT")"

cat > "$THROTTLE_BIN" <<'EOF'
#!/bin/bash
# Disable BD PROCHOT on ThinkPads so the CPU isn't forced to minimum frequency.
# MSR 0x1FC bit 0 is BD PROCHOT; clear it (reg & 0xFFFE).
modprobe msr
reg="$(rdmsr -d 0x1FC)"
if [ $((reg % 2)) -eq 1 ]; then
	wrmsr 0x1FC $((reg - 1))
fi
EOF
chmod 755 "$THROTTLE_BIN"

cat > "$MSR_UNIT" <<'EOF'
[Unit]
Description=Disable BD PROCHOT CPU throttling

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/throttlestop

[Install]
WantedBy=multi-user.target
EOF
chmod 644 "$MSR_UNIT"

systemctl daemon-reload
systemctl enable --now throttlestop.service
echo "installed $THROTTLE_BIN and $MSR_UNIT, enabled and applied"
