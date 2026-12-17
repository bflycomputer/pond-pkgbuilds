# Boot-entry fallback and update operations

## How the pieces fit together

- `pond-pm` (`libpm`, `pm`, `pm-root`): runs `paru` (VAUR), `flatpak`, and `nix` (including GPU profile sync). `libpm` snapshots boot-critical packages (`linux`, `linux-*` except headers/docs, `nvidia*`, `lib32-nvidia-*`, `dkms`, `mkinitcpio`, `grub`, `systemd`, `amd-ucode`, `intel-ucode`) with `pacman -Q` before and after updates, checks `/usr/lib/modules/$(uname -r)/vmlinuz` and the loaded NVIDIA module version, and arms a trial boot via `pkexec pm-root pond-boot-bless arm-auto`.
- `pond-pm-extension`: Vicinae launcher extension that serializes updates with `flock` (`$XDG_RUNTIME_DIR/pond-update.lock`), invokes `pm -u`, maps exit codes (`0` complete, `2` restart, anything else failed), resets stuck `updating` state on `EXIT`/`HUP`/`INT`/`TERM`, and notifies via `notify-send`.
- `pond-boot-bless`: helper binary, `/etc/grub.d/07_pond_boot_bless`, and `pond-boot-health.service` / `pond-boot-bless.service`, storing boot-trial state in a 1024-byte GRUB envblock on the FAT32 ESP (`/boot/efi/EFI/pond/grubenv`).

## Scope of automatic fallback

`pond-boot-bless` switches the GRUB boot entry; it does not create or restore Btrfs root snapshots and does not downgrade userspace packages.

- If a trial boot is not blessed, GRUB falls back to the first `linux-pond-lts` entry, or the first snapshot entry if no LTS entry is present.
- `arm-auto` refuses to arm if neither an LTS entry nor a snapshot entry exists in `/boot/grub/grub.cfg`.
- If a broken userspace library affects every kernel, boot into a Btrfs snapshot entry or repair packages manually with `pacman`.

## Requirements

- `x86_64` UEFI (`pond-pm` only depends on `pond-boot-bless` on `x86_64`).
- FAT12/FAT16/FAT32 (`vfat`/`fat`/`msdos`) mounted read-write at `/boot/efi`. Both `pond-boot-bless` and `pond-boot-bless.install` check the mountpoint so a stale `grubenv` on the root filesystem is never treated as the ESP.
- GRUB script uses only modules already built into Pond's `grubx64.efi` (`loadenv`, `fat`, `btrfs`, `test`, `search`, `search_fs_uuid`, etc.).

## State transitions and save_env failure handling

`idle` --(`arm-auto`)--> `pending` --(GRUB `save_env` succeeds)--> `trying` --(health OK + `bless`)--> `idle`

If GRUB fails to write `pond_boot_state=trying` (for example on a read-only or missing ESP), `07_pond_boot_bless` refuses to boot `${pond_boot_target}` and selects `${pond_boot_fallback}` instead so the machine does not loop on an unrecorded trial. If a `trying` boot reboots without being blessed, GRUB enters `fallback` and stays there until cleared.

## Health checks (`pond-boot-bless check`)

1. `/` is mounted read-write.
2. `/usr/lib/modules/$(uname -r)/vmlinuz` exists.
3. NVIDIA policy (shared with `libpm/src/update.rs`):
   - No NVIDIA userspace and no loaded `nvidia` module: pass.
   - Loaded `nvidia` module without userspace, or version mismatch: fail.
   - NVIDIA userspace installed with an NVIDIA GPU present and not blacklisted or bound to `nouveau`: missing or unloaded `nvidia` module fails.

## Manual recovery

Clear a stuck `fallback` or `pending` state:

```bash
sudo pond-boot-bless status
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
