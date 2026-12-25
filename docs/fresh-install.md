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

## 3. Pre-generate the host key and re-encrypt the secrets

Secrets are encrypted to the host's SSH host key, and a machine makes that
key on first boot — which is also the first activation. Generate it in the
installer instead, so the first boot already has working secrets.

The installer keeps Nix's experimental features off, which the rest of this
step needs (`nix run` with a `#` installable). Turn them on once for the shell;
`nixos-install` in step 4 enables them itself:

```bash
export NIX_CONFIG='experimental-features = nix-command flakes'
```

A freshly mounted root has no `/etc` yet — the install creates it, and that
runs after this step — so make the directory first. Check `/mnt` is really the
target disk before writing to it; on an unmounted `/mnt` the key would land on
the installer's own filesystem and be lost:

```bash
findmnt /mnt                      # must show the new ext4 root
sudo mkdir -p /mnt/etc/ssh
sudo ssh-keygen -t ed25519 -f /mnt/etc/ssh/ssh_host_ed25519_key -N ''
nix run nixpkgs#ssh-to-age < /mnt/etc/ssh/ssh_host_ed25519_key.pub
```

Skipping the `mkdir` fails at the end of `ssh-keygen` with
`Saving key ... failed: No such file or directory`, and skipping the export
fails the `nix run` with `experimental Nix feature 'nix-command' is disabled`.

### Add the recipient, then re-wrap the data key

`updatekeys` decrypts the file before it can re-wrap anything, so it has to run
where a key that already reads the file exists — normally the admin key on the
workstation, not the installer. And the order matters: `updatekeys` rewrites
the file's recipients from `.sops.yaml`, so a host that is not in its
`creation_rules` rule is silently left out and then cannot decrypt its own
secrets at boot.

1. Keep the recipient `ssh-to-age` printed.

2. On the workstation, add it to `.sops.yaml` — as `&nuc122` under `keys:` and
   in that file's own rule (`creation_rules` is first-match-wins, so the rule
   is per file):

   ```yaml
   keys:
     - &nuc122 age1...
   creation_rules:
     - path_regex: secrets/nuc122\.yaml$
       key_groups: [{ age: [*admin, *nuc122] }]
   ```

3. On the workstation, re-wrap the data key:

   ```bash
   nix run nixpkgs#sops -- updatekeys secrets/nuc122.yaml
   ```

   sops prints the recipients it is about to write. Read it: if the new host is
   missing, the rule edit did not match and the board would boot without
   secrets.

4. Get the two changed files into the installer's checkout — `secrets/<host>.yaml`
   is what `nixos-install` embeds, `.sops.yaml` is only needed to make the edit.
   Any transfer works; a push is convenient, not required:

   ```bash
   # from the installer, reading the workstation's checkout over SSH
   scp manoj@<workstation>:~/nuc-nix/secrets/nuc122.yaml secrets/
   ```

   If the workstation can push to the remote, `git commit` + `git push` there
   and `git pull` in the installer is the same thing; committing also keeps the
   change for the next install. Neither is needed to finish this one.

5. Confirm both recipients arrived:

   ```bash
   grep recipient secrets/nuc122.yaml    # admin and the new host
   ```

   If you pushed and the install later fails, main holds a file wrapped for a
   host key that exists only on that half-installed disk: re-run the install
   (a new host key means repeating steps 1-4) or keep the key on the USB.

Re-wrapping in the installer instead needs the admin private key carried
there, pointed at explicitly — sops does not always fall back to
`~/.config/sops/age/keys.txt`, so set it, e.g.
`export SOPS_AGE_KEY_FILE=/run/media/.../keys.txt`. Without a key that can
decrypt, it stops with `Failed to get the data key required to decrypt the
SOPS file`.

A flake copies the working tree of **tracked** files and ignores untracked
ones, so a file that is already tracked (these are) can simply be overwritten
in the installer's checkout — no commit, no stage, no push. A *new* file would
have to be `git add`ed. Either way it has to be in the installer's checkout
before `nixos-install`: the encrypted file is embedded in the system closure at
build time, so doing this after the install is too late for the first boot. If
you skipped it, the host boots with secrets unavailable; derive the key from
`/etc/ssh/ssh_host_ed25519_key` over SSH, run `updatekeys`, and deploy — see
[Host reinstall or new SSH host key](secrets.md#host-reinstall-or-new-ssh-host-key).

`/mnt` must be mounted (step 2) for the key to land on the target root, and
the file must allow root to read it: `ssh-keygen` writes it `0600`, which is
what sops-nix expects.

## 4. Install the system and reboot

```bash
sudo nixos-install --flake .#nuc121 --no-root-passwd
sudo reboot
```

`--no-root-passwd` is safe because the root password is disabled in the host
configuration and `manoj` logs in over SSH with a key. The account's console
password comes from `secrets/<host>.yaml`.

The host's `system.stateVersion` is set in `hosts/<name>/configuration.nix`
and records the release it was installed with: `26.05` for `nuc121`, `26.11`
for `nuc122`. A new machine starts on the current release; do not change an
existing host's value to match a nixpkgs bump, because it gates data
migrations rather than the system version.

## 5. Deploy after the install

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
