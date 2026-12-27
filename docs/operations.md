# Operations and housekeeping

These settings are shared, not per machine. Policy every host gets lives in
`modules/base.nix`; what the NUC7i7BNH board itself provides lives in
`modules/nuc7i7bnh.nix`. `hosts/<name>/configuration.nix` only overrides one
of them when that machine has a reason to differ.

| Setting                               | Where                    | Value                             | Effect                          |
| ------------------------------------- | ------------------------ | --------------------------------- | ------------------------------- |
| `nix.gc`                              | `modules/base.nix`       | weekly, `--delete-generations +5` | Keeps the 5 newest generations  |
| `auto-optimise-store`                 | `modules/base.nix`       | on                                | Hard-links identical store files |
| `boot.loader.grub.configurationLimit` | `modules/nuc7i7bnh.nix`  | 5                                 | At most 5 bootable generations  |
| `services.thermald`                   | `modules/nuc7i7bnh.nix`  | on                                | Kaby Lake thermal management    |
| `services.fwupd`                      | `modules/nuc7i7bnh.nix`  | on                                | Firmware updates; D-Bus activated |
| `services.smartd`                     | `modules/nuc7i7bnh.nix`  | on                                | Disk health warnings            |
| `journald SystemMaxUse`               | `modules/base.nix`       | `500M`                            | Bounds the journal              |
| `security.acme`                       | `modules/tls.nix`        | 90-day leaves, renewed at 30 days | Certificates from the Pi's CA   |

Disk is 232 GB with about 200 GB free on each board, so this is the whole
retention policy: the five newest generations are kept, and everything older
is deleted and collected every week. The GRUB limit matches, because a boot
entry is not a garbage-collector root — leaving more entries than the GC keeps
would offer old kernels whose store paths have already been removed.

`fwupd` is `inactive` until something calls it — that is normal for a
D-Bus-activated service. In legacy BIOS mode it warns that UEFI firmware
cannot be flashed; it still enumerates and can update other devices.

## Certificates and the CA

`security.acme` owns a timer per certificate
(`acme-renew-<name>.<domain>.timer`) and renews before the 90-day leaf
expires; `systemctl list-timers "acme-*"`
shows the schedule. Serving survives a Pi outage on the current leaf, but
issuance and renewal do not, so a healthy Pi — DNS, clock and the CA — is part
of housekeeping. See [HTTPS and certificates](tls.md#renewal-and-backup).

The CA's state is outside the flake and is the one backup that matters:

```bash
# On the Pi; keep a copy off the machine.
sudo tar czf /root/step-ca-$(date +%F).tgz -C /etc step-ca
```

`/etc/step-ca` holds the whole chain by decision, so losing it means a new
root and re-trusting every device — not a redeploy.
