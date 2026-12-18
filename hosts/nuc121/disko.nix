# Disk layout for nuc121: legacy BIOS boot, MBR (dos) disklabel, GRUB in the
# MBR — mirrors the parted/disklabel-type "dos" layout the host was originally
# installed with (Samsung 970 EVO Plus 250GB):
#   /dev/nvme0n1p1  ext4  bootable  root  ~remaining  -
#   /dev/nvme0n1p2  swap            swap  8.8G -> 9G here, 100% of the disk
#
# Structured after disko's example/legacy-table.nix, which upstream marks as a
# legacy-compat example; simplified for this disk: no ESP, bootable ext4 root,
# swap parked at the end of the disk. Bootloader is GRUB in the MBR, owned by
# boot.loader.grub.device = "/dev/nvme0n1" in ./configuration.nix.
{
  disko.devices = {
    disk = {
      main = {
        device = "/dev/nvme0n1";
        type = "disk";
        content = {
          type = "table";
          format = "msdos";
          partitions = [
            {
              name = "root";
              start = "1M";
              end = "-9G";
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
              start = "-9G";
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
