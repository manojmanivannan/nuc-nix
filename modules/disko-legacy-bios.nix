# Disk layout for the NUC7i7BNH mini PCs: legacy BIOS boot, MBR (dos)
# disklabel, GRUB in the MBR — mirrors the parted/disklabel-type "dos" layout
# the boards were originally installed with (Samsung 970 EVO Plus 250GB):
#
#   <disk>1  ext4  bootable  root  ~remaining  -
#   <disk>2  swap            swap  <swapSize>  -> 100% of the disk
#
# Structured after disko's example/legacy-table.nix, which upstream marks as a
# legacy-compat example; simplified for this disk: no ESP, bootable ext4 root,
# swap parked at the end of the disk. Bootloader is GRUB in the MBR, owned by
# boot.loader.grub.device = diskDevice in the host's configuration.nix.
#
# Only runs during a fresh install (see docs/fresh-install.md); it is
# destructive: the whole of diskDevice is wiped and repartitioned. Declaring
# the options on a running system does nothing to the disk.
{ diskDevice, swapSize ? "9G", ... }:

{
  disko.devices = {
    disk = {
      main = {
        device = diskDevice;
        type = "disk";
        content = {
          type = "table";
          format = "msdos";
          partitions = [
            {
              name = "root";
              start = "1M";
              end = "-${swapSize}";
              part-type = "primary";
              bootable = true;
              content = {
                type = "filesystem";
                format = "ext4";
                mountpoint = "/";
              };
            }
            {
              name = "swap";
              start = "-${swapSize}";
              end = "100%";
              part-type = "primary";
              content = {
                type = "swap";
              };
            }
          ];
        };
      };
    };
  };
}
