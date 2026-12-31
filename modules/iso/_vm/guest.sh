#!/usr/bin/env bash
# Delivered over ttyS0, run as the autologin user, not via a test backdoor.
set -Eeuo pipefail
export SYSTEMD_PAGER=cat
trap 'set +x; sudo -n journalctl -b -n 50 --no-pager; echo RECOVERY-FAILED' ERR
set -x

test "$(id -un)" = "$1"
test "$(id -u)" != 0
test "$(sudo -n id -u)" = 0
grep -F 'console=ttyS0' /proc/cmdline
cat /etc/recovery/version /etc/recovery/filesystems.json
cd /etc/nixos
for file in docs/recovery.md flake.nix .tack/{default.nix,pins.toml,pins.lock.json}; do
	test -s "$file"
done
reports=$(find . -name facter.json -print)
test -z "$reports"
for tool in glow nvme smartctl tcpdump restic rclone nixos-facter; do
	command -v "$tool"
done
lsblk -f
ip -br address
systemctl --failed
sudo -n udevadm settle --timeout=60

inactive() {
	local unit=mnt-recovery-$1.mount
	test "$(systemctl show -p LoadState --value "$unit")" = loaded
	test "$(systemctl show -p ActiveState --value "$unit")" = inactive
	if findmnt -M "/mnt/recovery/$1"; then return 1; fi
}
for host in iot marin zelda; do inactive "$host"; done

inspect() {
	local host=$1 uuid=$2 type=$3 unit=mnt-recovery-$1.mount root=/mnt/recovery/$1
	local device=/dev/disk/by-uuid/$uuid
	# The fixture must be writable at the block layer, not protected by QEMU.
	test "$(sudo -n blockdev --getro "$device")" = 0
	systemctl cat "$unit"
	sudo -n systemctl start "$unit"
	findmnt -M "$root" -t "$type" -O ro,nosuid,nodev,noexec
	test "$(sudo -n findmnt -nr -M "$root" -o UUID)" = "$uuid"
	test "$(sudo -n cat "$root/sentinel")" = "$host-sentinel"
	# These are writable disposable images. Require EROFS even for root,
	# rather than accepting a failed sudo invocation or a permissions error.
	if sudo -n env LC_ALL=C sh -c 'echo changed >> "$1"' sh "$root/sentinel" 2>/tmp/write-error; then
		echo "Unexpected write on $host" >&2
		return 1
	fi
	grep -F 'Read-only file system' /tmp/write-error
	sudo -n systemctl stop "$unit"
	inactive "$host"
}
inspect iot "$2" ext4
inspect marin "$3" btrfs
set +x
echo RECOVERY-PASSED
sudo -n systemctl poweroff
