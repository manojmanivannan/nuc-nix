# Fresh install using disko

The disk layout lives in `modules/disko-legacy-bios.nix`: an msdos disklabel
with a bootable ext4 root partition (everything except the last `swapSize`,
9 GiB by default) and a swap partition at the end. The module is
parameterized by the host's `diskDevice` in `flake.nix`, and each host points
`boot.loader.grub.device` at the same disk. The swap size is the
`homelab.disk.swapSize` option; override it in the host's
`configuration.nix` if 9 GiB is wrong for the disk.

`swapSize` is an option rather than a function argument because the module
system resolves every named argument through `_module.args`, so a defaulted
one (`swapSize ? "9G"`) is an error — `attribute 'swapSize' missing` — not a
fallback. `just test` evaluates the disko script for that reason. The layout mirrors what the
boards were originally installed with; disko only re-provisions when you run
it — `just deploy` never touches the disk.

> **Destructive.** Run the steps below only from the NixOS installer. They
> rewrite `diskDevice` completely: both partitions, `mkfs.ext4` on root,
> `mkswap` on swap.

The examples use `nuc121`; substitute the host you are installing (`nuc122`
on the second board). Its identity and disk are on its entry in the `hosts`
list in `flake.nix`.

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
disabled`. `nixos-install --flake` in step 4 enables the features itself, so it
needs no flag.

Equivalent without the nixpkgs run:

```bash
sudo nix --extra-experimental-features 'nix-command flakes' build \
  .#nixosConfigurations.nuc121.config.system.build.diskoScript
sudo result/bin/disko
```

Either way, verify with `lsblk -f` that `nvme0n1p1` is ext4 mounted at `/mnt`
and `nvme0n1p2` is swap before moving on.

## 3. Secrets for the first boot

Secrets are encrypted to each host's SSH host key, and a machine generates that
key on its first boot — which is also its first activation. Before the install
there is nothing to encrypt to, so the file stays as it is and the gap is
crossed the other way round: install with a root password, and wrap the file
once the host exists, from the workstation. The key is then read over SSH, so
nothing has to be typed or copied at the console.

Step 4 is what sets that password: `nixos-install` asks for it when
`--no-root-passwd` is left off. After the reboot, log in at the console as
`root` (sshd still refuses root; `PermitRootLogin` says nothing about the
console), join Wi-Fi with `nmtui` as in step 5, then wrap the secrets from the
workstation:

```bash
new=$(ssh manoj@nuc122 'sudo cat /etc/ssh/ssh_host_ed25519_key.pub' | nix run nixpkgs#ssh-to-age)
sed -i '' -E "s|(&nuc122) age1[a-z0-9]+|\1 $new|" .sops.yaml   # BSD sed on macOS
SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt nix run nixpkgs#sops -- updatekeys --yes secrets/nuc122.yaml
just deploy nuc122
ssh manoj@nuc122 'sudo passwd -l root'
```

The `sed` matters as much as `updatekeys`: `updatekeys` rewrites the file's
recipients from `.sops.yaml`, so a host missing from its `creation_rules` rule
is silently left out and then cannot decrypt its own secrets at boot. `&` in a
sed *replacement* means "the whole match", hence the `\1` standing in for the
literal `&nuc122`. **Reinstalling?** The key was regenerated on the wiped disk,
so replace the existing recipient rather than adding a second one; the old one
can decrypt nothing.

Until that deploy lands, `manoj` has no password at all — a `!` in
`/etc/shadow` — and `/run/secrets-for-users` does not exist. That is expected
rather than damage: SSH key authentication and passwordless sudo do not depend
on a password, so the workstation can do the rest. Lock root again afterwards.

Secrets here are installed by an activation script, not a systemd unit
(`sops.useSystemdActivation` is off), so `systemctl status
sops-install-secrets` reports *unit not found* even when the deploy worked.

## 4. Install the system and reboot

```bash
sudo nixos-install --flake .#nuc121
sudo reboot
```

No `--no-root-passwd`: the prompt it causes is the only way into the console on
a board that has neither a network profile nor decrypted secrets yet, and
`manoj` cannot log in until step 3 is finished and deployed.

The host's `system.stateVersion` is set in `hosts/<name>/configuration.nix`
and records the release it was installed with: `26.05` for `nuc121`, `26.11`
for `nuc122`. A new machine starts on the current release; do not change an
existing host's value to match a nixpkgs bump, because it gates data
migrations rather than the system version.

## 5. First boot: get on the network

The board has booted with no network at all, and this is where it gets one.

Why it is not automatic: `ipv4Address` in `flake.nix` is intent, not
configuration. The boards reach the LAN over Wi-Fi, whose passphrase must stay
out of the store, so the address has to come from somewhere else — here a DHCP
reservation on the router, keyed to the board's Wi-Fi MAC. Until a profile
exists, `just deploy` fails with `ssh: connect to host 192.168.1.122 port 22:
Operation timed out`.

Log in at the console as `root` with the password from step 4 — `manoj` has no
password until the deploy in step 3, so the console will reject it — and run
`nmtui`: **Activate a connection** → the SSID → the passphrase. That is the
whole address setup. The reservation hands out `192.168.1.122`, so IPv4 stays
**Automatic** and nothing on the host repeats the address.

The resolver is the one thing DHCP gets wrong: the lease usually carries the
router's own DNS rather than Pi-hole. Check what the lease gave you before
changing anything — `cat /etc/resolv.conf`; if `192.168.1.223` is already the
first nameserver, the router's DHCP is handing it out and this step is done.
Otherwise set it, and tell NetworkManager to drop the DHCP-supplied list.
`nmtui` has no field for that on an automatic connection, so use `nmcli`
(`nmcli con show` prints the profile name):

```bash
nmcli con mod <profile> \
  ipv4.dns "192.168.1.223 192.168.1.1" \
  ipv4.ignore-auto-dns yes
nmcli con up <profile>
```

`ignore-auto-dns` is what makes those two the only resolvers; without it
NetworkManager keeps the DHCP-supplied servers alongside them, and the order it
resolves in is not the one you want. The address and gateway still come from the
lease. The search domain is separate: add `ipv4.dns-search "home.arpa"` if the
router does not send one, or the short name (`isstracker`, rather than the
fully qualified `isstracker.home.arpa`) will not resolve.

The profile survives reboots and rebuilds, so this is a one-time step per
board. If a cable is also plugged in, the wired link may win the default route
— unplug it once the Wi-Fi profile is active, or SSH over `nuc122.local` while
both are up.

Check from the workstation before moving on:

```bash
ping 192.168.1.122
ssh manoj@nuc122 'ip -4 addr show wlp58s0'    # the reserved address
ssh manoj@nuc122 'cat /etc/resolv.conf'       # nameserver 192.168.1.223 first
```

The address must be the reserved one. If it is not, the reservation is keyed to
a different MAC — compare `ip link show wlp58s0` on the board with the entry in
the router. A board with no reservation carries the address on the profile
instead, with `ipv4.method manual` and `ipv4.addresses`; the recipe is in
[The NUC itself](networking.md#the-nuc-itself).

`nuc122.local` (Avahi mDNS) works without Pi-hole or the router if the name
does not resolve yet.

A rejected password for `manoj` after step 3 has deployed means the secret did
not decrypt: that is a secrets problem, not a forgotten password. [First
boot](troubleshooting.md#first-boot) covers both halves — putting a profile on
the disk from the installer USB, and resetting the password.

## 6. Deploy after the install

The installed generation is whatever the flake said when it was built. Deploy
the host to pick up any later changes:

```bash
just deploy nuc121
```

and verify as in [Deploying](deployment.md#verify-a-deploy).

## The msdos deprecation warning

Disko's `table` type (used here for the legacy msdos disklabel) warns that it
is outdated and recommends GPT. A NUC7i7BNH booting legacy BIOS cannot switch
disk label types without reinstalling, so the warning is expected. If a host
ever moves to UEFI, migrate the layout to GPT with an ESP per
[the disko guide](https://github.com/nix-community/disko/blob/master/docs/table-to-gpt.md).
