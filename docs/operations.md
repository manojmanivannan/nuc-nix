# Operations and housekeeping

These settings live in `hosts/nuc121/configuration.nix`.

| Setting                                  | Value                              | Effect                                   |
| ---------------------------------------- | ---------------------------------- | ---------------------------------------- |
| `nix.gc`                                 | weekly, `--delete-older-than 14d`  | Keeps two weeks of store                 |
| `auto-optimise-store`                    | on                                 | Hard-links identical store files         |
| `boot.loader.grub.configurationLimit`    | 10                                 | At most 10 bootable generations          |
| `services.thermald`                      | on                                 | Kaby Lake thermal management             |
| `services.fwupd`                         | on                                 | Firmware updates; D-Bus activated        |
| `services.smartd`                        | on                                 | Disk health warnings                     |
| `journald SystemMaxUse`                  | `500M`                             | Bounds the journal                       |

Disk is 232 GB with about 200 GB free, so this is the whole retention policy.
A generation kept by GRUB is a store root, so GC will not remove it.

`fwupd` is `inactive` until something calls it — that is normal for a
D-Bus-activated service. In legacy BIOS mode it warns that UEFI firmware
cannot be flashed; it still enumerates and can update other devices.
