# Everything that is a property of the NUC7i7BNH board itself, so every host
# built on this board shares it. Machine identity and the boot disk are per
# host (flake.nix, hosts/<name>/configuration.nix), which is why nothing here
# names a machine or a device.
{ ... }:

{
  # Kaby Lake firmware thermal management.
  services.thermald.enable = true;
  # Firmware updates through fwupd/LVFS.
  services.fwupd.enable = true;
  # SMART monitoring; alerts go to the journal (and root's mail if ever set up).
  services.smartd.enable = true;

  # The board boots legacy BIOS (no /sys/firmware/efi), so GRUB owns the whole
  # disk; each host points boot.loader.grub.device at its own disk.
  boot.loader.grub = {
    enable = true;
    # Keep the last 5 generations bootable, matching the retention in nix.gc
    # (modules/base.nix). A GRUB entry is not a garbage-collector root, so an
    # entry kept longer than the GC retention would point at a store path that
    # has already been deleted.
    configurationLimit = 5;
  };
}
