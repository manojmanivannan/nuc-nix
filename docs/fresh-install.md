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
disabled`. `nixos-install --flake` in step 5 enables the features itself, so it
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

Secrets are encrypted to each host's SSH host key, and a machine makes that
key on first boot — which is also the first activation. There are two routes
around that. **Route A is the default**, because it needs nothing typed or
copied at the console.

### Route A: let the machine make its key (default)

Skip the rest of this step, and in step 5 run `nixos-install` *without*
`--no-root-passwd` so that it prompts for a root password:

```bash
sudo nixos-install --flake .#nuc122      # no --no-root-passwd this time
```

Log in at the console as `root` (sshd still refuses root; `PermitRootLogin`
says nothing about the console), join Wi-Fi with `nmtui` as in step 6, and
wrap the secrets from the workstation afterwards — there the host key can be
read over SSH, so nothing has to be typed at the machine:

```bash
new=$(ssh manoj@nuc122 'sudo cat /etc/ssh/ssh_host_ed25519_key.pub' | nix run nixpkgs#ssh-to-age)
sed -i '' -E "s|(&nuc122) age1[a-z0-9]+|\1 $new|" .sops.yaml   # BSD sed on macOS
SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt nix run nixpkgs#sops -- updatekeys --yes secrets/nuc122.yaml
just deploy nuc122
ssh manoj@nuc122 'sudo passwd -l root'
```

Until that deploy lands `manoj` has no password at all — a `!` in
`/etc/shadow` — and `/run/secrets-for-users` does not exist. That is expected
rather than damage: SSH key authentication and passwordless sudo do not depend
on a password, so the workstation can do the rest. Lock root again afterwards.

Secrets here are installed by an activation script, not a systemd unit
(`sops.useSystemdActivation` is off), so `systemctl status
sops-install-secrets` reports *unit not found* even when the deploy worked.

### Route B: pre-generate the host key and wrap the file first

This is the only route where the *first* boot already has secrets, so `manoj`
can log in at the console immediately. It costs moving a 62-character age
recipient from the installer to the workstation, which is why it is not the
default — if that is awkward, take route A.

The installer keeps Nix's experimental features off, which this route needs
(`nix run` with a `#` installable). Turn them on once for the shell;
`nixos-install` in step 5 enables them itself:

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
The key must stay `0600` and root-owned, which is what sops-nix expects.

#### Add the recipient, then re-wrap the data key

`updatekeys` decrypts the file before it can re-wrap anything, so it has to run
where a key that already reads the file exists — normally the admin key on the
workstation, not the installer. The order matters too: `updatekeys` rewrites
the file's recipients from `.sops.yaml`, so a host that is not in its
`creation_rules` rule is silently left out and then cannot decrypt its own
secrets at boot.

Substituting the recipient without copying it by hand — `\1` stands in for the
literal `&nuc122`, because `&` in a sed replacement means "the whole match":

```bash
# in the installer: derive and substitute in one go
new=$(nix run nixpkgs#ssh-to-age < /mnt/etc/ssh/ssh_host_ed25519_key.pub)
sed -i "s|\(&nuc122\) age1[a-z0-9]*|\1 $new|" .sops.yaml
grep -n nuc122 .sops.yaml
```

On macOS the same edit is a BSD `sed`, which needs its in-place suffix spelled
out:

```bash
sed -i '' -E "s|(&nuc122) age1[a-z0-9]+|\1 $new|" .sops.yaml
```

Either way the workstation's copy needs it too — type the
recipient there, or bring `.sops.yaml` back with `scp`. **Reinstalling?** The
key was regenerated on the wiped disk, so replace the existing `&nuc122`
rather than adding a second one; the old recipient can decrypt nothing.

Then re-wrap, where the admin key is:

```bash
SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt nix run nixpkgs#sops -- updatekeys --yes secrets/nuc122.yaml
```

sops prints the recipients it is about to write. Read it: if the new host is
missing, the rule edit did not match and the board would boot without secrets.
Only `secrets/<host>.yaml` has to reach the installer's checkout — that file is
what `nixos-install` embeds; `.sops.yaml` was only needed to make the edit:

```bash
# from the installer, reading the workstation's checkout over SSH
scp manoj@<workstation>:~/nuc-nix/secrets/nuc122.yaml secrets/
grep recipient secrets/nuc122.yaml    # admin and the new host
```

A push from the workstation and a `git pull` in the installer is the same
thing, and committing keeps the change for the next install; neither is needed
to finish this one. If you push and the install later fails, main holds a file
wrapped for a key that exists only on that half-installed disk — re-run the
install (a new key means repeating this section) or keep the key on the USB.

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
you skipped it, route A is the recovery path — see
[Host reinstall or new SSH host key](secrets.md#host-reinstall-or-new-ssh-host-key).

## 4. Optional: Wi-Fi on the disk before the first boot

**Skip this** if you expect to log in at the console after the install: step 6
joins the network interactively with `nmtui` instead, which is the normal
route. Do it when the board has no cable and you want it reachable at its
static address from the very first boot — or when you would rather not depend
on the sops password working before you have any network access.

The Wi-Fi connection made in the installer belongs to the installer and does
not carry over. A profile written here does, because NetworkManager keeps
connections in `/etc/NetworkManager/system-connections/` on the host's own
disk. It is also where the passphrase is allowed to live: it never enters the
Nix store, git, or the system closure. Substitute the SSID exactly (it is
case-sensitive), the passphrase, and the host's address from its `flake.nix`
entry:

```bash
sudo mkdir -p /mnt/etc/NetworkManager/system-connections
sudo tee /mnt/etc/NetworkManager/system-connections/home.nmconnection >/dev/null <<'EOF'
[connection]
id=home
type=wifi
autoconnect=true

[wifi]
mode=infrastructure
ssid=<SSID>

[wifi-security]
key-mgmt=wpa-psk
psk=<PASSPHRASE>

[ipv4]
method=manual
address1=192.168.1.122/24,192.168.1.1
dns=192.168.1.223;192.168.1.1;
dns-search=home.arpa;
EOF
sudo chown root:root /mnt/etc/NetworkManager/system-connections/home.nmconnection
sudo chmod 600 /mnt/etc/NetworkManager/system-connections/home.nmconnection
```

The `chmod 600` is not optional: NetworkManager ignores a connection file that
`root` does not own and only `root` can read, and does so quietly. The `[ipv4]`
block is the static address — the same fields step 6 sets under `nmtui` — so
the board is reachable at `192.168.1.122` from its first boot and step 6
becomes a verification rather than a setup.

A passphrase containing `;`, or with a leading or trailing space, needs
quoting in this file; `nmtui` in step 6 avoids the question entirely, which is
the other reason to skip this step.

If the network is WPA3-only, use `key-mgmt=sae` instead of `wpa-psk`; a
WPA2/WPA3 network accepts `wpa-psk` and is what most routers run.

## 5. Install the system and reboot

With **route B** (secrets already wrapped to the host key):

```bash
sudo nixos-install --flake .#nuc121 --no-root-passwd
sudo reboot
```

`--no-root-passwd` is safe there because `manoj` logs in over SSH with a key
and the account's console password comes from `secrets/<host>.yaml`. With
**route A**, drop `--no-root-passwd` instead and set a password at the prompt —
it is the only way into the console until the secrets are wrapped:

```bash
sudo nixos-install --flake .#nuc121
sudo reboot
```

The host's `system.stateVersion` is set in `hosts/<name>/configuration.nix`
and records the release it was installed with: `26.05` for `nuc121`, `26.11`
for `nuc122`. A new machine starts on the current release; do not change an
existing host's value to match a nixpkgs bump, because it gates data
migrations rather than the system version.

## 6. First boot: get on the network

If you did step 4, the board is already on the LAN at its static address: run
the check at the end of this step and move on. Otherwise it has booted with no
network at all, and this is where it gets one.

Why it is not automatic: `ipv4Address` in `flake.nix` is intent, not
configuration. The boards reach the LAN over Wi-Fi, whose passphrase must stay
out of the store, so the address lives on a NetworkManager profile on the
host, and a fresh install has none. Until one exists, `just deploy` fails with
`ssh: connect to host 192.168.1.122 port 22: Operation timed out`.

Log in at the console as `manoj` — the password comes from
`secrets/<host>.yaml` — and run `nmtui`:

1. **Activate a connection** → pick the SSID → enter the passphrase → back.
   That connects over DHCP, so it is enough to confirm the radio and the key.
2. **Edit a connection** → the Wi-Fi entry you just created → IPv4 =
   **Manual**, then fill in:

   | Field          | Value                          |
   | -------------- | ------------------------------ |
   | Addresses      | `192.168.1.122/24`             |
   | Gateway        | `192.168.1.1`                  |
   | DNS servers    | `192.168.1.223, 192.168.1.1`   |
   | Search domain  | `home.arpa`                    |

   Set IPv6 to **Disabled** (or leave it Automatic if the LAN has it). Choose
   OK, then Quit.
3. Activate it again so the manual address takes effect: `nmtui` → **Activate
   a connection** → the profile, or `sudo nmcli con up <profile>`.

`nmcli con show` prints the profile's name. The same settings, scripted:

```bash
nmcli con show               # find the profile name
nmcli con mod <profile> \
  ipv4.method manual \
  ipv4.addresses 192.168.1.122/24 \
  ipv4.gateway 192.168.1.1 \
  ipv4.dns "192.168.1.223 192.168.1.1" \
  ipv4.dns-search "home.arpa"
nmcli con up <profile>
```

The profile is what takes effect; `ipv4Address` is only what it has to match
(see [The NUC itself](networking.md#the-nuc-itself)). It survives reboots and
rebuilds, so this is a one-time step per board. If a cable is also plugged in,
the wired link may win the default route — unplug it once the Wi-Fi profile is
active, or SSH over `nuc122.local` while both are up.

Check from the workstation before moving on:

```bash
ping 192.168.1.122
ssh manoj@nuc122 'ip -4 addr show wlp58s0'
```

`nuc122.local` (Avahi mDNS) works without Pi-hole or the router if the name
does not resolve yet.

If the console rejects `manoj`'s password, the secret did not decrypt: that is
a secrets problem, not a forgotten password, and there is no way in at the
console. [First boot](troubleshooting.md#first-boot) covers both halves — put
this same profile on the disk from the installer USB, and reset the password.

## 7. Deploy after the install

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
