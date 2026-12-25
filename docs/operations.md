# Operations and housekeeping

These settings are shared, not per machine. Policy every host gets lives in
`modules/base.nix`; what the NUC7i7BNH board itself provides lives in
`modules/nuc7i7bnh.nix`. `hosts/<name>/configuration.nix` only overrides one
of them when that machine has a reason to differ.

| Setting                               | Where                    | Value                             | Effect                          |
| ------------------------------------- | ------------------------ | --------------------------------- | ------------------------------- |
| `nix.gc`                              | `modules/base.nix`       | weekly, `--delete-older-than 14d` | Keeps two weeks of store        |
| `auto-optimise-store`                 | `modules/base.nix`       | on                                | Hard-links identical store files |
| `boot.loader.grub.configurationLimit` | `modules/nuc7i7bnh.nix`  | 10                                | At most 10 bootable generations |
| `services.thermald`                   | `modules/nuc7i7bnh.nix`  | on                                | Kaby Lake thermal management    |
| `services.fwupd`                      | `modules/nuc7i7bnh.nix`  | on                                | Firmware updates; D-Bus activated |
| `services.smartd`                     | `modules/nuc7i7bnh.nix`  | on                                | Disk health warnings            |
| `journald SystemMaxUse`               | `modules/base.nix`       | `500M`                            | Bounds the journal              |

Disk is 232 GB with about 200 GB free on each board, so this is the whole
retention policy. A generation kept by GRUB is a store root, so GC will not
remove it.

`fwupd` is `inactive` until something calls it — that is normal for a
D-Bus-activated service. In legacy BIOS mode it warns that UEFI firmware
cannot be flashed; it still enumerates and can update other devices.
