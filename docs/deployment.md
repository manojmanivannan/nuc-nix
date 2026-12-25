# Deploying

[nuc-nix](../README.md) builds and activates on the target host over SSH. The
workstation only evaluates the flake and forwards the build.

## Prerequisites

On the workstation:

- Nix with flakes enabled (`nix --version`).
- `nixos-rebuild-ng` 27 or newer (`nixos-rebuild --help`). This workstation has
  `--elevate=sudo`; older clients use `--use-remote-sudo`.
- `just` — if it is not installed, prefix any recipe with
  `nix run nixpkgs#just --`, or install it once with
  `nix profile add nixpkgs#just`.
- `sops` — likewise not installed; `just secrets <host>` runs it through
  nixpkgs.
- SSH access to `manoj@<host>` with a key listed in `modules/base.nix`.

On the host, nothing needs preparing: `manoj` is in
`nix.settings.trusted-users`, which is what lets a non-root user build and
serve the closure. The GHCR packages are public — the tracker's image and the
meal planner's two — so no registry credentials are needed to pull them.

## What `just deploy` does

Every recipe that targets a machine takes the host name. It defaults to
`nuc121`, so `just deploy` and `just deploy nuc121` are the same; name the
host when you mean the other board:

```bash
just deploy nuc121
# or
just deploy nuc122
```

For `nuc121` it expands to:

```bash
nixos-rebuild switch \
  --flake .#nuc121 \
  --build-host manoj@nuc121 \
  --target-host manoj@nuc121 \
  --elevate=sudo
just refresh nuc121
```

The host name is substituted everywhere above. The final pull-and-restart
step belongs to the app containers the host runs — the tracker on `nuc121`,
the meal planner's backend and frontend on `nuc122`, while whoami stays on
its pinned tag. On a host that runs neither, the switch is the whole deploy.

- `--build-host` copies the flake to the NUC and builds the system there. The
  container image is **not** built here — it comes from GHCR.
- `--target-host` runs activation there over SSH.
- `--elevate=sudo` wraps activation in sudo, which is passwordless for `wheel`
  on these hosts.

The final `pull` runs before the restart, so a failed pull leaves the
previously running container alone. `docker pull` runs without `sudo`
because `manoj` is in the `docker` group; only the systemd restart still needs
root. That group is root-equivalent — see
[Design notes](design.md#docker-without-sudo-means-root-equivalent).

This is equivalent to the older `rebuild-nixos` wrapper. Do **not** run it
under `sudo` on the workstation: it is unnecessary, and `sudo`'s
`secure_path` will not find the binary.

With TLS enabled, the first deploy also issues one certificate per app from
the CA on the Pi. The module orders the certificate ahead of the vhost; if a
switch nevertheless fails because `fullchain.pem` is missing, start
`acme-<name>.<domain>` and deploy again — see
[HTTPS and certificates](tls.md#troubleshooting).

A deploy does not touch Pi-hole, but it does depend on it: the names must
resolve and the Pi's CA must be reachable for a new or renewed certificate.
The `address=` line and the per-app `dns.hosts` records live on the Raspberry
Pi and are set there by hand — see
[Networking and names](networking.md#dns-one-wildcard-plus-one-record-per-app).

## Check before deploying

Evaluate one host's system, including all `assertions`, without building or
touching the host:

```bash
just check nuc121
# same as
nix eval .#nixosConfigurations.nuc121.config.system.build.toplevel.drvPath
```

`check` takes the host like every other recipe; run it once per host you mean
to deploy. Build remotely without activating:

```bash
nixos-rebuild build --flake .#nuc121 --build-host manoj@nuc121
```

Run the eval-only access checks (nothing is built). Unlike the others this
evaluates **every** host in the flake — the SSH/user policy is checked
everywhere, and the ingress checks only where nginx is enabled. They are
described in [Remote access](access.md#access-checks):

```bash
just test
# same as
nix eval --impure --json --expr 'import ./tests/access.nix {}'
```

New files must be visible to the flake. A git repository is copied by its
index, so `git add` (or commit) any new module before evaluating.

## Verify a deploy

The SSH commands below assume `nuc121`, the host most deploys target;
substitute the host you deployed.

```bash
# health
ssh manoj@nuc121 'systemctl is-system-running; systemctl --failed'

# what is actually running vs. what was built
ssh manoj@nuc121 'readlink -f /run/current-system /run/booted-system'

# effective SSH policy
ssh manoj@nuc121 'sudo sshd -T | grep -Ei "^(passwordauthentication|kbdinteractiveauthentication|permitrootlogin|allowusers|x11forwarding) "'
```

A fresh second connection is the real test for SSH changes:

```bash
ssh -o BatchMode=yes manoj@nuc121 true
```

If that fails, do not close the session you already have.

From the workstation, check the app paths end to end:

```bash
dig +short isstracker.home.arpa @192.168.1.223    # -> 192.168.1.121
curl --cacert ca/root.crt -sI https://isstracker.home.arpa  # -> HTTP/1.1 200
dig +short mealplanner.home.arpa @192.168.1.223   # -> 192.168.1.122
curl --cacert ca/root.crt -s https://mealplanner.home.arpa/api/health
```

Read the body rather than relying on `curl -I`: the catch-all page answers
every unknown name under `home.arpa` with a 200, so a 200 alone can be
`nuc121`'s page and not the app. `dig` says which host answered, so check
both.

A host that serves no apps has nothing at ports 80 and 443 to curl; the health
and SSH checks above are the whole verification there.

## If a switch fails mid-way

A failed switch can leave its transient unit loaded (not just failed), and the
next deploy then dies with "Unit nixos-rebuild-switch-to-configuration was
already loaded or has a fragment file". Clear the leftover on the same host
(shown for `nuc121`) before redeploying:

```bash
ssh manoj@nuc121 'sudo systemctl stop nixos-rebuild-switch-to-configuration.service; sudo systemctl reset-failed nixos-rebuild-switch-to-configuration.service'
```

## Rolling back

The previous generation stays bootable. Either roll back in place (each host
keeps its own generations; the example is `nuc121`):

```bash
ssh manoj@nuc121 'sudo nixos-rebuild switch --rollback'
```

or reboot and pick the previous entry in the GRUB menu. Fix the flake and
deploy again.

If you are locked out rather than merely broken, see
[Remote access](access.md#locked-out).

## Rebooting

A switch activates the configuration immediately but does not change the
running kernel. Reboot the host you switched when the kernel or initrd
changed (`nuc121` below):

```bash
ssh manoj@nuc121 'sudo reboot'
```

To see whether the running kernel differs from the built one:

```bash
ssh manoj@nuc121 uname -r                                   # running
ssh manoj@nuc121 'readlink -f /run/current-system/kernel'   # latest
```

## Updating inputs

```bash
just update               # nix flake update — every input
nix flake update nixpkgs  # just nixpkgs
```

Then check and deploy each host: `just check nuc121 && just deploy nuc121`,
and the same for any other board. `flake.lock` is shared, so one update moves
every host; hosts do not track channels.

### Release line

The flake follows `nixos-26.11`. The 26.05 line was deprecated when 26.11
shipped on 2026-12-03 and stops receiving security updates after 2026-12-31.

To move to the next release:

1. Change `nixpkgs.url` in `flake.nix`.
2. `nix flake update nixpkgs`.
3. Check and deploy one host at a time, so a failure is easy to attribute.

Keep each host's `system.stateVersion` as it was installed. It gates data
migrations and does not follow the nixpkgs branch: `nuc121` stays on `26.05`
because that is the release it was provisioned with, while `nuc122` started
on `26.11`. A deploy does not switch the running kernel; after a kernel bump,
reboot as described [above](#rebooting).
