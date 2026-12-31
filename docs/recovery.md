# Recovery ISO and netboot (x86_64)

**Booting is not a no-write guarantee.** Disconnect unrelated disks. If writes
are unacceptable, use a hardware write blocker before boot. On I/O errors,
stop probing and image to separate storage; work on a copy, not the original.

## Prepare before an outage

From a trusted checkout (`just iso` builds only the ISO):

```fish
just recovery-release
and cd result/recovery-x86_64-linux-*
and sha256sum -c SHA256SUMS
```

Keep `result/recovery-x86_64-linux-<revision>/` together. Check all four files
against the trusted manifest after copying; stop on any failure.

- **ISO:** attach `recovery.iso` as virtual optical media or image it to a
  verified expendable USB stick (overwrites it). Use the one-time boot menu.
- **Netboot:** serve `netboot.ipxe`, `bzImage` and `initrd` side by side on a
  trusted provisioning network. Never mix builds.
  From iPXE, get a lease with `dhcp`, then `chain http://SERVER/PATH/netboot.ipxe`
  using the actual release URL. Check DHCP, URLs and server logs if it stalls.

## At the Fish console

```fish
glow /etc/nixos/docs/recovery.md
command cat /etc/recovery/version /etc/recovery/filesystems.json
lsblk -o NAME,MODEL,SERIAL,SIZE,TYPE,FSTYPE,LABEL,UUID,RO,MOUNTPOINTS
command ls -l /dev/disk/by-id
sudo blkid -c /dev/null
findmnt
swapon --show
ip -br addr
ip route
sudo systemctl --failed
sudo journalctl -b -k
```

The JSON describes configured layouts, not detected hardware. Match serial,
size, partition, filesystem and UUID. **Stop** for duplicate UUIDs or labels
(including clones), ambiguous devices, active swap or any existing mount of
the candidate, including another subvolume. Isolate and recheck. A single
`by-uuid` symlink does not prove uniqueness.

For hardware details use `sudo nixos-facter`; keep reports private. For network
trouble check `nmcli device status`, `nmtui` (Wi-Fi) and `sudo systemctl status sshd`.
Copy the read-only reference to live scratch for edits:

```fish
set work (mktemp -d)
and command cp -R /etc/nixos/. "$work/"
and chmod -R u+w "$work"
and echo "$work"
```

The filtered snapshot omits `facter.json` and resolved inputs. It is not an
install source. Save needed notes elsewhere before reboot.

## Inspect an installed system

Only `iot` (ext4, `noload`), `marin` and `zelda` (Btrfs `@`, `rescue=nologreplay`)
have manual UUID root units. They request read-only mounts without journal/log
replay. Dirty data may look stale or fail to mount; do not drop the guards.

```fish
set host iot  # replace after identification
set root /mnt/recovery/$host
set unit mnt-recovery-$host.mount
sudo systemctl cat $unit
# Check What, Where and Options before starting.
sudo systemctl start $unit
and findmnt -M $root -o SOURCE,TARGET,FSTYPE,OPTIONS
```

Verify the source, subvolume and `ro` before reading. On failure inspect
`sudo journalctl -b -u $unit`. No separate home, Nix store or EFI partition
is mounted by these units.

**Manual identification only:** `link` uses Btrfs labels `Linux` (`@nixos`)
and `TeraData` (`@nix`). `impa`'s disko path selects a provisioning disk, not
an installed root UUID (`@root`, `@nix`). Verify each partition independently;
use `ro,rescue=nologreplay,nosuid,nodev,noexec` with the correct `subvol=` for each
Btrfs mount. Set `$root` to the manual root mountpoint and mount `@nix` at
`$root/nix` before checking generations.

```fish
sudo ls -l $root/nix/var/nix/profiles/ | grep system
sudo journalctl --directory=$root/var/log/journal --list-boots
sudo journalctl --directory=$root/var/log/journal -b BOOT_ID -o short-monotonic > ~/boot-debug.log
```

Substitute the target boot ID. Persistent logs may be absent, especially after
an early freeze. Don't follow absolute store links into the live system.
Unmount manual children first, then `sudo systemctl stop $unit` for a unit
mount. Confirm with `findmnt` before disconnecting.

If writes are authorized, try an older installed generation from the boot menu
before repair. Back up the EFI system partition first and verify firmware mode,
target root, `/nix`, loader and ESP (`/boot/efi` on `link`, `/boot` on the other
four). Limine is the fleet default; `marin` selects systemd-boot. Never run a
blind bootloader reinstall from the live root.

## Restore files to separate staging only

The media includes `restic` and `rclone`, not your credentials. Supply access
separately; remote backends need connectivity and their own authentication.
Verify `/mnt/staging` is a **different writable disk** with enough space, not
the source, repository or live root. Replace both placeholders.

```fish
set repo 'REPOSITORY'
restic -r "$repo" snapshots
set snap 'SNAPSHOT_ID'  # check host, time and paths
restic -r "$repo" ls $snap
findmnt -M /mnt/staging
and df -h /mnt/staging
and set stage (mktemp -d /mnt/staging/restore.XXXXXX)
and restic -r "$repo" restore $snap --target "$stage" --verify
```

Inspect staged contents and ownership. Never restore in place.

## Preview a blank replacement disk

`lib/recovery-disko.nix` describes a **new whole-disk GPT**, not repair or
migration. Applying it would erase existing partitions. It is separate from
`just install`; it neither preserves UUIDs nor updates host declarations.
Review new identifiers and mounts before boot. From a full checkout, evaluate
only (dummy device, no disk access by Disko):

```fish
nix eval --impure --json --expr '
  let
    nixpkgs = (import ./.tack).nixpkgs;
    lib = nixpkgs.lib;
    host = "marin";
    device = "/dev/disk/by-id/EXAMPLE";
    espSize = "1G";
    confirm = "ERASE marin /dev/disk/by-id/EXAMPLE";
  in import ./lib/recovery-disko.nix {
    inherit lib host device espSize confirm;
    swapSize = "8G";
  }'
```

`confirm` must match `ERASE ${host} ${device}` exactly. This checks text, not
identity, emptiness or capacity. Sizes are positive integer strings ending in
`M` or `G`; supply `swapSize` only for `marin` and `zelda` (required for both).

- `iot` uses ext4. `impa` reuses its Disko layout with the supplied disk and ESP size.
- `link` covers only the OS disk and ESP. Plan external `/nix`, data and swap separately.
- `zelda` is Linux-only: no Windows preservation. Disable resume until the new
  resume device and swapfile offset have been verified and configured.

## Install over SSH instead (destructive)

Only with explicit wipe approval, verified backups and an already declared
[host and disko layout](new-host.md). Confirm the installer IP, SSH fingerprint
(`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` at console) and target
`by-id` disk. Unmount recovery mounts. From the full checkout on the deploy
machine, use the authorized LAN or mesh source and the Colmena key:

```fish
ssh-add ~/.ssh/colmena
ssh -i ~/.ssh/colmena -o ForwardAgent=no root@INSTALLER_IP lsblk
# Only after matching the console and reviewing the disk to erase:
just install HOST INSTALLER_IP
```

This runs nixos-anywhere and writes `modules/HOST/facter.json` in the checkout.
Plan for network and Nix input access. Boot from disk and verify console and SSH
before [secret enrolment](new-host.md#5-enrol-the-ssh-host-key-as-an-agenix-recipient).

## Acceptance drill

Use `just recovery-vm` to test the actual ISO offline in QEMU (BIOS, no KVM
needed, no physical drives attached). The test compares disposable ext4 and
Btrfs disk hashes before and after boot. Nix may reuse a cached result without
booting a fresh VM. This does not test UEFI, netboot or target installation.

Separately boot iPXE in a disposable VM on an isolated LAN, then disconnect.
Check version, reference copy, omitted reports and discovery offline. Verify
no automatic recovery mounts. With a unique matching test disk check manual
start, source, `ro`, replay guards and stop; with a clone, stop at discovery.
Test restore to separate scratch storage. Record build, boot path and failures.
