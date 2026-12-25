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
#
# `diskDevice` comes from the host entry in flake.nix as a specialArg, which is
# why it can be a plain function argument. `swapSize` cannot be one with a
# default: the module system resolves every named argument through
# `_module.args` before the function's own default is ever consulted
# (lib/modules.nix, applyModuleArgs), so `swapSize ? "9G"` is an error rather
# than a fallback — "attribute 'swapSize' missing". It is an option instead,
# which also lets a host override it.
{ config, lib, diskDevice, ... }:

let
  inherit (config.homelab.disk) swapSize;
in
{
  options.homelab.disk.swapSize = lib.mkOption {
    type = lib.types.str;
    default = "9G";
    example = "12G";
    description = ''
      Size of the swap partition at the end of the disk, as parted understands
      it ("9G", "9GiB", "512M"). Only read when disko partitions the disk, so
      changing it on an installed host does nothing until the next fresh
      install.
    '';
  };

  config.disko.devices = {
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
