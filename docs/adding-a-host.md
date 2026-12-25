# Adding a host

Adding a machine should not mean copying `nuc121`'s configuration. The
policy every board shares is in `modules/`; a host is an entry in the flake
plus a thin `hosts/<name>/configuration.nix`. The example below adds a
third board called `nuc123`; substitute your own name and values.

Work through the list in order. The secrets steps come before the install,
but the host key does not exist until the machine boots, so read
[Fresh-host secrets bootstrap](#7-fresh-host-secrets-bootstrap) before you
start.

## 1. Decide the identity fields

Each field is declared once, on the host's entry in the `hosts` list in
`flake.nix`, and passed to the host's configuration as a `specialArg`. They
are the source of truth the running machine is expected to match.

| Field            | Becomes                                      | Notes |
| ---------------- | -------------------------------------------- | ----- |
| `name`           | `nixosConfigurations.<name>`, `hosts/<name>/`, `secrets/<name>.yaml` | Keep it the board's short name. |
| `hostname`       | `networking.hostName`                        | Also the mDNS `<hostname>.local` name. |
| `domain`         | `networking.domain`, and the suffix nginx builds vhosts from | The zone Pi-hole serves; `home.arpa` on every host, so apps are `<app>.home.arpa` everywhere. See [One flat namespace](networking.md#one-flat-namespace). |
| `ipv4Address`    | Nothing (Nix does not apply it)              | The static address the NetworkManager profile on the host must match. |
| `defaultGateway` | Nothing                                      | Likewise. `192.168.1.1` on this LAN. |
| `diskDevice`     | The disk `disko` partitions and GRUB installs into | The whole disk, e.g. `/dev/nvme0n1`. Never a partition. |

`makeSystem` defaults `system` to `x86_64-linux`; every board here shares it.

## 2. Add the flake entry

In the `hosts` list:

```nix
{
  name = "nuc123";
  hostname = "nuc123";
  domain = "home.arpa";
  ipv4Address = "192.168.1.123";
  defaultGateway = "192.168.1.1";
  diskDevice = "/dev/nvme0n1";
}
```

`makeSystem` derives `sopsFile = ./secrets/nuc123.yaml` from `name`, so the
file must exist (step 6). That is what keeps one host from reading another's
secrets.

## 3. Generate the hardware configuration

`hardware-configuration.nix` is discovered, not written by hand. In the
installer, after disko has mounted the target at `/mnt`:

```bash
sudo nixos-generate-config --root /mnt
mkdir -p hosts/nuc123
cp /mnt/etc/nixos/hardware-configuration.nix hosts/nuc123/
```

Copying a sibling's file is fine to get a same-board machine booting — that
is how `nuc122` started — but regenerate it after the first boot and prefer
the generated file if anything differs (NIC names and disk serials are
discovered, not assumed).

Delete the generated `fileSystems` and `swapDevices` blocks. The mounts come
from `modules/disko-legacy-bios.nix`, and keeping both declarations conflicts
at evaluation (the sibling files carry a comment where the blocks were).

## 4. Write the thin configuration

`hosts/nuc123/configuration.nix` holds only what is unique to the machine:
the module imports, its boot disk, its `stateVersion` and its services.

```nix
{ diskDevice, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ../../modules/base.nix          # manoj, SSH, housekeeping
    ../../modules/nuc7i7bnh.nix     # thermald, fwupd, smartd, GRUB
    ../../modules/disko-legacy-bios.nix
  ];

  boot.loader.grub.device = diskDevice;

  system.stateVersion = "26.11";
}
```

`stateVersion` is the release the machine was installed with, and gates data
migrations — not the nixpkgs branch it runs. A new machine starts on the
current release (`26.11`); do not change it afterwards. `nuc121` stays on
`26.05` for that reason. See [Deployment](deployment.md#release-line).

## 5. Give it a static address

The address in `flake.nix` is documentation plus intent; something on the
host has to apply it. Which one depends on how the board reaches the LAN. A
freshly installed board has no profile at all and so comes up offline, which
makes this the first thing to do after the reboot — at the console with
`nmtui`, or by writing the profile before that reboot: see
[First boot](fresh-install.md#6-first-boot-get-on-the-network) and
[Wi-Fi on the disk](fresh-install.md#4-optional-wi-fi-on-the-disk-before-the-first-boot).

**Wi-Fi** — join the network once, find the profile name, then make the
address manual on it:

```bash
nmcli con show
nmcli con mod <profile> \
  ipv4.method manual \
  ipv4.addresses 192.168.1.123/24 \
  ipv4.gateway 192.168.1.1 \
  ipv4.dns "192.168.1.223 192.168.1.1" \
  ipv4.dns-search "home.arpa"
nmcli con up <profile>
```

The passphrase stays in NetworkManager, never in the Nix store — see
[Design notes](design.md#wifi-credentials-stay-out-of-the-store).

**Wired** — there is no passphrase to protect, so the address can live in
the host's configuration. NetworkManager must leave the link alone or it
will overwrite what Nix sets:

```nix
networking.networkmanager.unmanaged = [ "<interface>" ];
networking.interfaces.<interface>.ipv4.addresses = [{
  address = "192.168.1.123";
  prefixLength = 24;
}];
networking.defaultGateway = "192.168.1.1";
networking.nameservers = [ "192.168.1.223" "192.168.1.1" ];
```

Either way, keep the flake entry and the host in agreement; Nix cannot check
one against the other. The full `nmcli` rationale is in
[The NUC itself](networking.md#the-nuc-itself).

## 6. Create the secrets file and recipients

A host with no secrets file cannot evaluate (`sopsFile` points at it) and
would fail activation trying to decrypt.

1. Bootstrap the file from an existing host. It stays encrypted:

   ```bash
   cp secrets/nuc121.yaml secrets/nuc123.yaml
   ```

   The copy is still encrypted to `nuc121` until you re-encrypt it (step 7),
   so treat it as a placeholder, not as protection.

2. Add a rule for it in `.sops.yaml`. Use a per-file rule, because
   `creation_rules` is first-match-wins and a shared pattern would give every
   host the same recipients:

   ```yaml
   creation_rules:
     - path_regex: secrets/nuc121\.yaml$
       key_groups: [{ age: [*admin, *nuc121] }]
     - path_regex: secrets/nuc123\.yaml$
       key_groups: [{ age: [*admin] }]   # add *nuc123 once the host key exists
   ```

3. Set the values — the copy carries `nuc121`'s password hash and Mapbox
   token, which may not be what this host should have:

   ```bash
   just secrets nuc123
   ```

Once step 7 has re-encrypted the file to the new host, a host can decrypt only
its own file: `nuc121` has no key for `secrets/nuc123.yaml` (and vice versa),
so compromising one board does not hand over the other's secrets. The admin
key remains the way to edit either from the workstation. See
[Secrets](secrets.md).

## 7. Fresh-host secrets bootstrap

The host recipient is derived from `/etc/ssh/ssh_host_ed25519_key`, which the
machine generates on its first boot. Until then there is nothing to encrypt
to, so `just deploy` on a freshly installed board fails with
`failed to decrypt` unless you plan for it. Pick one:

**Install a first generation with a root password (default).** Change nothing
about the secrets beforehand: install with
`nixos-install --flake .#nuc123` — no `--no-root-passwd` — and log in at the
console as `root` to get the board onto the network. Then derive the recipient
from the running host over SSH, re-encrypt, and deploy; the deploy is what
gives `manoj` its password and root can be locked again afterwards. Nothing
has to be typed or copied at the console. The commands are
[route A of the fresh install](fresh-install.md#route-a-let-the-machine-make-its-key-default).

**Pre-generate the host key in the installer instead.** This is the only path
where the *first* boot already has working secrets, at the cost of moving the
62-character recipient to the workstation.

```bash
# The installer keeps nix-command and flakes off; `nix run` needs both.
export NIX_CONFIG='experimental-features = nix-command flakes'
sudo mkdir -p /mnt/etc/ssh     # the fresh root has no /etc yet
sudo ssh-keygen -t ed25519 -f /mnt/etc/ssh/ssh_host_ed25519_key -N ''
nix run nixpkgs#ssh-to-age < /mnt/etc/ssh/ssh_host_ed25519_key.pub
```

Add that recipient as `&nuc123` in `.sops.yaml` and to the nuc123 rule
(`sed` writes it without a copy — see
[route B](fresh-install.md#route-b-pre-generate-the-host-key-and-wrap-the-file-first)),
then re-encrypt **before** installing:

```bash
nix run nixpkgs#sops -- updatekeys secrets/nuc123.yaml
```

`updatekeys` has to decrypt the data key first, so run it where the admin key
is available, and make sure the installer's checkout sees the new ciphertext
(scp it, or push on the workstation and pull in the installer).

Either way, finish by checking the file decrypts on the host itself — the
command is in [Decrypt by hand](secrets.md#decrypt-by-hand-from-the-host).

## 8. Stage, check, install, deploy

A flake copies the working tree of tracked files and ignores untracked ones,
so new files are invisible until they are staged (files that already exist in
the repo need no `git add`):

```bash
git add hosts/nuc123 secrets/nuc123.yaml flake.nix .sops.yaml
just check nuc123    # evaluate, including every assertion
just test            # the eval-only checks, across every host
```

If the disk is blank, provision it now — the destructive disko and
`nixos-install` steps are in [Fresh install](fresh-install.md). Then:

```bash
just deploy nuc123
```

The recipe builds and activates on the host itself; `host` defaults to
`nuc121`, which is why it must be named here. Verify with the commands in
[Deploying](deployment.md#verify-a-deploy).

## 9. Add Pi-hole names, if the host serves apps

A host with nothing behind nginx needs no DNS change: `nuc123.local` over
mDNS is enough to reach it. Once it serves a name, that name needs an exact
record, because the wildcard `address=/home.arpa/192.168.1.121` sends
everything it does not recognise to `nuc121`:

```bash
# On the Raspberry Pi. dns.hosts is an array of hosts-file lines, and the
# whole array is replaced, so keep the entries already there.
sudo pihole-FTL --config dns.hosts \
  '["192.168.1.123 demo.home.arpa"]'
```

One record per app on this host, not per host; an app on `nuc121` needs none.
dnsmasq answers a named record before the wildcard, so `demo.home.arpa` goes to
`nuc123` while `isstracker.home.arpa` keeps going to `nuc121`. Forgetting the
record is the usual mistake: the name resolves to `nuc121` and lands on its
catch-all page, which lists `nuc121`'s apps. See
[DNS: one wildcard plus one record per app](networking.md#dns-one-wildcard-plus-one-record-per-app).

## 10. Put a service on it

A service module and `modules/reverse-proxy.nix` are imported in the host's
`configuration.nix`, and the service's port is declared in the same file:

```nix
imports = [
  ../../modules/demo.nix
  ../../modules/reverse-proxy.nix
];

homelab.ingress.apps.demo = 8501;
```

That yields `demo.home.arpa` and opens port 80; step 9's record is what points
the name here. See [Adding an app](networking.md#adding-an-app).
