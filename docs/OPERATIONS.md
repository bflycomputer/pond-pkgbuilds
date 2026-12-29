# Boot-entry fallback and update operations

## How the pieces fit together

- `pond-pm` (`libpm`, `pm`, `pm-root`): runs `paru` (VAUR), `flatpak`, and `nix` (including GPU profile sync). `libpm` snapshots boot-critical kernel, initramfs, bootloader, microcode, and NVIDIA driver packages (`linux`, `linux-pond*`, `linux-lts`, `linux-zen`, `linux-hardened`, `linux-cachyos*`, `nvidia*`, `lib32-nvidia-*`, `dkms`, `mkinitcpio`, `grub`, `amd-ucode`, `intel-ucode` — excluding `linux-firmware*`, `linux-tools*`, headers, docs, and `systemd`) with `pacman -Q` before and after updates, checks `/usr/lib/modules/$(uname -r)/vmlinuz` and the loaded NVIDIA module version, and arms a trial boot via `pkexec pm-root pond-boot-bless arm-auto`.
- `pond-pm-extension`: Vicinae launcher extension that serializes updates with `flock` (`$XDG_RUNTIME_DIR/pond-update.lock`), invokes `pm -u`, maps exit codes (`0` complete, `2` restart, anything else failed), resets stuck `updating` state on `EXIT`/`HUP`/`INT`/`TERM`, and notifies via `notify-send`.
- `pond-boot-bless`: helper binary, `/etc/grub.d/07_pond_boot_bless`, system units (`pond-boot-health.service`, `pond-boot-bless.service`), and user notification unit (`pond-boot-rollback-notify.service`), storing boot-trial state in a 1024-byte GRUB envblock on the FAT32 ESP (`/boot/efi/EFI/pond/grubenv`).

## Scope and limits of "healthy"

`pond-boot-bless` switches the GRUB boot entry; it does not create or restore Btrfs root snapshots and does not downgrade userspace packages.

- If a trial boot is not blessed, GRUB falls back to the first `linux-pond-lts` entry, or the first snapshot entry if no LTS entry is present.
- `arm-auto` refuses to arm if neither an LTS entry nor a snapshot entry exists in `/boot/grub/grub.cfg`, or if `/boot/grub/grub.cfg` does not include the `07_pond_boot_bless` state machine.
- **What `pond-boot-health.service` checks (and does not check)**: it verifies `/` is mounted `rw`, `/usr/lib/modules/$(uname -r)/vmlinuz` exists, and the NVIDIA module matches userspace when an NVIDIA GPU is active. It runs before `boot-complete.target` and does **not** verify display modesetting, Wayland/compositor startup, or graphical login. A kernel that boots to a black screen can still be blessed; use the GRUB menu (LTS or snapshot entry) if display output breaks.

## Requirements

- `x86_64` UEFI (`pond-pm` only depends on `pond-boot-bless` on `x86_64`).
- FAT12/FAT16/FAT32 (`vfat`/`fat`/`msdos`) mounted read-write at `/boot/efi`. Both `pond-boot-bless` and `pond-boot-bless.install` trigger `x-systemd.automount` if present and verify the FAT mount so a stale `grubenv` on the root filesystem is never treated as the ESP.
- GRUB script uses only modules already built into Pond's `grubx64.efi` (`loadenv`, `fat`, `btrfs`, `test`, `search`, `search_fs_uuid`, etc.).

## State transitions, rollback notice, and clearing `fallback`

`idle` --(`arm-auto`)--> `pending` --(GRUB `save_env` succeeds)--> `trying` --(health OK + `bless`)--> `idle`

- If GRUB fails to write `pond_boot_state=trying` (for example on a read-only or missing ESP), `07_pond_boot_bless` refuses to boot `${pond_boot_target}` and selects `${pond_boot_fallback}` instead.
- If a `trying` boot reboots without being blessed, GRUB enters `fallback`, `pond-boot-bless bless` writes `/run/pond-boot-rolled-back`, and the state stays `fallback` until cleared.
- **How you find out**: on graphical login, `pond-boot-rollback-notify.service` runs `pond-boot-bless notify-rollback` (sending a critical `notify-send` alert if `libnotify` is installed), and `pm -u` prints a warning when `/run/pond-boot-rolled-back` is present.
- **How to return to a protected trial**: retry the update and restart, or run `sudo pond-boot-bless arm-auto` to arm a fresh `pending -> trying -> idle` trial with fallback protection intact.
- **When to use `clear`**: `sudo pond-boot-bless clear` removes fallback protection and boots the newest kernel directly with no automatic fallback. Only use `clear` when you are certain the newest kernel boots cleanly.

## Health checks (`pond-boot-bless check`)

1. `/` is mounted read-write.
2. `/usr/lib/modules/$(uname -r)/vmlinuz` exists.
3. NVIDIA policy (shared with `libpm/src/update.rs`):
   - No NVIDIA userspace and no loaded `nvidia` module: pass.
   - Loaded `nvidia` module without userspace, or version mismatch: fail.
   - NVIDIA userspace installed with an NVIDIA GPU present and not blacklisted (honoring `modprobe.d(5)` `*.conf` precedence) or bound to `nouveau`: missing or unloaded `nvidia` module fails.

## Manual recovery

Inspect state or re-arm a protected trial from `fallback`:

```bash
sudo pond-boot-bless status
sudo pond-boot-bless arm-auto
```

Only if you are certain the newest kernel works and want to remove fallback protection completely:

```bash
sudo pond-boot-bless clear
```

Repair or reinitialize `/boot/efi/EFI/pond/grubenv`:

```bash
findmnt /boot/efi   # must be vfat and rw
sudo umount /boot/efi
sudo fsck.vfat -a /dev/disk/by-partlabel/EFI
sudo mount /boot/efi
sudo rm -f /boot/efi/EFI/pond/grubenv
sudo pond-boot-bless init
```

If neither kernel boots: press `e` on an LTS or snapshot entry at the GRUB menu, or boot a live USB, mount the Btrfs root subvolume and ESP, `arch-chroot /mnt`, check `/var/log/pacman.log`, downgrade or reinstall the broken package, run `mkinitcpio -P`, `pond-boot-bless clear`, and `grub-mkconfig -o /boot/grub/grub.cfg`.
