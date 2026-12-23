# Fresh install using disko

The disk layout lives in `hosts/nuc121/disko.nix`: an msdos disklabel on
`/dev/nvme0n1` with a bootable ext4 root partition (everything except the last
9 GiB) and a swap partition at the end. GRUB is installed into the MBR by
`boot.loader.grub.device`. The layout mirrors what the host was originally
installed with; disko only re-provisions when you run it — `just deploy` never
touches the disk.

> **Destructive.** Run the steps below only from the NixOS installer. They
> rewrite `/dev/nvme0n1` completely: both partitions, `mkfs.ext4` on root,
> `mkswap` on swap.

## 1. Boot the installer and fetch the flake

Boot the NixOS installer USB on the NUC, get a root shell and network
(`sudo systemctl start wpa_supplicant` if needed), then:

```bash
git clone https://github.com/manojmanivannan/nuc-nix && cd nuc-nix
```

## 2. Partition, format and mount the target disk

The NixOS 26.11 installer ships with Nix's experimental features turned off, and
both the flake reference and `nix-command` need them enabled explicitly. Use the
combined mode: `destroy` on its own only repartitions, leaving the filesystems
unformatted and unmounted.

```bash
sudo nix --extra-experimental-features 'nix-command flakes' run \
  github:nix-community/disko -- \
  --mode destroy,format,mount --flake .#nuc121
```

Without the flag Nix stops with `experimental Nix feature 'nix-command' is
disabled`. `nixos-install --flake` in step 3 enables the features itself, so it
needs no flag.

Equivalent without the nixpkgs run:

```bash
sudo nix --extra-experimental-features 'nix-command flakes' build \
  .#nixosConfigurations.nuc121.config.system.build.diskoScript
sudo result/bin/disko
```

Either way, verify with `lsblk -f` that `nvme0n1p1` is ext4 mounted at `/mnt`
and `nvme0n1p2` is swap before moving on.

## 3. Install the system and reboot

```bash
sudo nixos-install --flake .#nuc121 --no-root-passwd
sudo reboot
```

`--no-root-passwd` is safe because the root password is disabled in
`configuration.nix` and `manoj` logs in over SSH with a key.

## 4. Re-encrypt the secrets

The fresh host has a new SSH host key, so sops can no longer decrypt
`secrets/nuc121.yaml` — `just deploy` will report `failed to decrypt`.
Re-encrypt for the new host and update your known_hosts; see
[Host reinstall or new SSH host key](secrets.md#host-reinstall-or-new-ssh-host-key).

## The msdos deprecation warning

Disko's `table` type (used here for the legacy msdos disklabel) warns that it
is outdated and recommends GPT. A NUC7i7BNH booting legacy BIOS cannot switch
disk label types without reinstalling, so the warning is expected. If the host
ever moves to UEFI, migrate the layout to GPT with an ESP per
[the disko guide](https://github.com/nix-community/disko/blob/master/docs/table-to-gpt.md).
