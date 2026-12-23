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
- `sops` — likewise not installed; `just secrets` runs it through nixpkgs.
- SSH access to `manoj@nuc121` with a key listed in
  `hosts/nuc121/configuration.nix`.

On the host, nothing needs preparing: `manoj` is in
`nix.settings.trusted-users`, which is what lets a non-root user build and
serve the closure. The GHCR package is public, so no registry credentials are
needed to pull the container image.

## What `just deploy` does

```bash
just deploy
```

expands to:

```bash
nixos-rebuild switch \
  --flake .#nuc121 \
  --build-host manoj@nuc121 \
  --target-host manoj@nuc121 \
  --elevate=sudo
ssh manoj@nuc121 \
  'docker pull ghcr.io/manojmanivannan/liveisstracker-streamlit:latest && sudo systemctl restart docker-iss-tracker'
```

- `--build-host` copies the flake to the NUC and builds the system there. The
  container image is **not** built here — it comes from GHCR.
- `--target-host` runs activation there over SSH.
- `--elevate=sudo` wraps activation in sudo, which is passwordless for `wheel`
  on this host.

The final `pull` runs before the restart, so a failed pull leaves the
previously running container alone. `docker pull` runs without `sudo` because
`manoj` is in the `docker` group; only the systemd restart still needs root.
That group is root-equivalent — see [Design notes](design.md#docker-without-sudo-means-root-equivalent).

This is equivalent to the older `rebuild-nixos .#nuc121` wrapper. Do **not**
run it under `sudo` on the workstation: it is unnecessary, and `sudo`'s
`secure_path` will not find the binary.

A deploy does not touch Pi-hole. Its `home.arpa` wildcard lives on the
Raspberry Pi and is set there once — see
[Networking and names](networking.md#dns-one-pihole-wildcard).

## Check before deploying

Evaluate the whole system, including all `assertions`, without building or
touching the host:

```bash
just check
# same as
nix eval .#nixosConfigurations.nuc121.config.system.build.toplevel.drvPath
```

Build remotely without activating:

```bash
nixos-rebuild build --flake .#nuc121 --build-host manoj@nuc121
```

Run the eval-only access checks (nothing is built) — these are described in
[Remote access](access.md#access-checks):

```bash
just test
# same as
nix eval --impure --json --expr 'import ./tests/access.nix {}'
```

New files must be visible to the flake. A git repository is copied by its
index, so `git add` (or commit) any new module before evaluating.

## Verify a deploy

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

From the workstation, check the app path end to end:

```bash
dig +short isstracker.home.arpa @192.168.1.223   # -> 192.168.1.121
curl -sI http://isstracker.home.arpa             # -> HTTP/1.1 200
```

## If a switch fails mid-way

A failed switch can leave its transient unit loaded (not just failed), and the
next deploy then dies with "Unit nixos-rebuild-switch-to-configuration was
already loaded or has a fragment file". Clear the leftover before
redeploying:

```bash
ssh manoj@nuc121 'sudo systemctl stop nixos-rebuild-switch-to-configuration.service; sudo systemctl reset-failed nixos-rebuild-switch-to-configuration.service'
```

## Rolling back

The previous generation stays bootable. Either roll back in place:

```bash
ssh manoj@nuc121 'sudo nixos-rebuild switch --rollback'
```

or reboot and pick the previous entry in the GRUB menu. Fix the flake and
deploy again.

If you are locked out rather than merely broken, see
[Remote access](access.md#locked-out).

## Rebooting

A switch activates the configuration immediately but does not change the
running kernel. Reboot when the kernel or initrd changed:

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

Then `just check` and `just deploy`. The flake pins everything in
`flake.lock`; hosts do not track channels.

### Release line

The flake follows `nixos-26.11`. The 26.05 line was deprecated when 26.11
shipped on 2026-12-03 and stops receiving security updates after 2026-12-31.

To move to the next release:

1. Change `nixpkgs.url` in `flake.nix`.
2. `nix flake update nixpkgs`.
3. `just check`, then `just deploy` on its own, so a failure is easy to
   attribute.

Keep `system.stateVersion = "26.05"`. It gates data migrations and does not
follow the nixpkgs branch. A deploy does not switch the running kernel;
after a kernel bump, reboot as described [above](#rebooting).
