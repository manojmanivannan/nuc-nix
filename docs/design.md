# Design notes

Why the setup looks the way it does, and what is deliberately missing.

## Hosts are data, policy is shared

A machine's identity — its name, hostname, domain, address, gateway and disk
— is data in the `hosts` list in `flake.nix`, passed to that host's
configuration as `specialArgs`. The policy every board obeys (the `manoj`
account, SSH, locales, nix settings, housekeeping) lives in
`modules/base.nix`; what the NUC7i7BNH board itself provides lives in
`modules/nuc7i7bnh.nix`. `hosts/<name>/configuration.nix` is deliberately
thin: module imports, its boot disk, its `stateVersion` and its services. A
second identical board is an entry in that list, not a copy of the first
board's configuration, so the two cannot drift.

## Build on the target

The workstation is x86_64 Linux and could build locally, but each NUC already
holds the 26.11 store, so `--build-host` keeps deploys fast and independent of
the workstation's store. The container image is not built by Nix at all: it is
published from the app repo, where its Dockerfile and pinned requirements
live, so image updates neither grow the Nix store nor require a host rebuild.

## Loopback container, nginx in front

Docker installs its own DNAT rules ahead of the NixOS `INPUT` chain, so a
published port is reachable even when `allowedTCPPorts` does not list it —
that is why `:8501` worked with no firewall rule. Binding the container to
`127.0.0.1` and fronting it with nginx removes that LAN surface and gives one
place to add names. Only nginx (ports 80 and 443) is a native service and
therefore needs a firewall entry. Unlisted ports are refused rather than
dropped (`rejectPackets`), so a client learns at once that nothing serves
them; on 443 the catch-all vhost refuses the TLS handshake rather than
answering with another app's certificate.

## Names

Pi-hole's Local DNS table is exact-match only, so the wildcard that answers the
whole `home.arpa` namespace comes from a dnsmasq `address=` line, and nginx's
`Host` header does the per-app routing. That splits the problem cleanly: the
default host needs one DNS record for all time, and the catch-all vhost makes
an unknown name obviously wrong instead of silently serving an app.

Because every unknown name lands there, that page is also the namespace's
directory, so it lists the apps of both boards with the host that answers each.
Its own apps it knows; the other host's cannot be discovered, since DNS and not
the flake decides where a name goes, so they are declared in
`homelab.ingress.directory` — one line per remote app, mirroring that app's
Pi-hole record. It is the one place where a name appears twice, and
`tests/access.nix` checks the two still agree.

The namespace is shared. Every host declares `domain = "home.arpa"`, so apps
are `<app>.home.arpa` on both boards and nothing in the name says which machine
serves one. DNS carries that: `nuc121` keeps the wildcard, and each app on
another host gets one exact `dns.hosts` record, which dnsmasq answers before
the wildcard.

The alternative was a per-host suffix (`nuc122.home.arpa`) — one Pi-hole line
per host instead of one per app. It was rejected because it puts a hostname in
every URL, creates two namespaces to remember, and renames the service if it
ever moves to another board. With two hosts and a handful of apps, the per-app
record is the smaller thing to maintain.

One consequence to guard: because the suffix is shared, an app name may be
declared on only one host. A duplicate would be answered by whichever host DNS
points at, so the other copy would look installed and be unreachable;
`tests/access.nix` fails the build on a duplicate instead. Details in
[Networking and names](networking.md#dns-one-wildcard-plus-one-record-per-app).

## A private certificate authority

`home.arpa` is special-use, so no public CA will issue for it, and the
alternative — renaming every app to a domain one controls — buys nothing at
home. The CA is step-ca on the Raspberry Pi that runs Pi-hole, deliberately
outside this flake: the Pi is a hand-managed appliance, and putting its CA in
the flake would make the NUCs' trust depend on a host the flake does not
manage anyway. The whole chain (root and intermediate) lives on the Pi, which
is the simple ceremony at the cost of one backup that matters: losing
`/etc/step-ca` means a new root and re-trusting every device. Only the public
root is committed, in `ca/root.crt`, and every NUC trusts it declaratively.
Unknown names stay on `http://`: the catch-all refuses TLS instead of
borrowing another vhost's certificate, so browsers fall back as they did
before. See [HTTPS and certificates](tls.md).

## Legacy BIOS

The NUC7i7BNH boards have no `/sys/firmware/efi`, so GRUB owns the host's
`diskDevice` (both use `/dev/nvme0n1`) and the disk uses an msdos disklabel.
Switching to systemd-boot or GPT would need a repartition — see
[Fresh install](fresh-install.md).

## Secrets

Encrypting to the host's SSH host key means nothing readable by the host lives
in git, and no separate age key has to be installed on the host. One file per
host means a board can decrypt only its own secrets; the cost is that a
host-key change requires re-encrypting that host's file — see
[Secrets](secrets.md#host-reinstall-or-new-ssh-host-key).

## WiFi credentials stay out of the store

The static address is either set on a NetworkManager profile on the host
(`toob-CB70F8` on `nuc121`), applied imperatively with `nmcli` or `nmtui`, or
arrives as a DHCP reservation on the router, with the profile then only pinning
the resolver; both commands are in
[Networking and names](networking.md#the-nuc-itself). It survives
reboots and rebuilds, and the Wi-Fi passphrase never enters the Nix store.
Each host is still described in one place: `flake.nix` declares its hostname,
domain, address and gateway, and the profile is expected to match. Only the
passphrase, and the act of applying the manual address to the profile, stay
outside Nix.

The same profile can be written into `/mnt` from the installer USB, which is
the way back in when the console password did not decrypt and there is no
cable — see
[troubleshooting](troubleshooting.md#no-cable-put-the-wi-fi-profile-on-the-disk).
A normal install does not need it: `nmtui` at the console writes the profile
([step 5](fresh-install.md#5-first-boot-get-on-the-network)).

## Passwordless sudo

It is what makes unattended remote activation work, and `manoj` is already a
trusted user. See [Remote access](access.md#passwordless-sudo).

## Docker without sudo means root-equivalent

On a host that runs a container, `manoj` is in the `docker` group, so the CLI
works on the root daemon with no `sudo`. That group can bind-mount `/` and
start a privileged container, so it is equivalent to `wheel`. Membership is
for inspecting the system-managed container (`docker ps`, `docker logs`,
`docker images`), not for running workloads that should be declared in Nix.
The module that enables Docker grants the group, so a host that runs no
container does not carry it. Group membership applies to new login sessions,
so it takes effect on the next SSH connection after the switch.

`just refresh` relies on this: `docker pull` runs unprivileged, and only the
systemd restart uses `sudo`.

## Not included

Deliberately absent, because they cost more than they buy at this scale:
`deploy-rs`/`colmena`, `cloudflared`, `nixos-hardware` (its
`intel-nuc-7i3bnb` profile only adds thermald and fstrim, both covered here),
and `system.autoUpgrade`.

Tailscale as a subnet router is the next likely addition.

(`disko` was added for declarative disk layout; it only runs during a fresh
install — see [Fresh install](fresh-install.md).)
