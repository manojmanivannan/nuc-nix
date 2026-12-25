# nuc-nix

NixOS configuration for the homelab mini PCs, managed as one flake. The
system is built on the target host and activated over SSH from a workstation;
the application image comes from GHCR. Two identical Intel NUC7i7BNH boards
share one set of modules: `nuc121` runs the ISS tracker, and `nuc122` serves a
sample whoami app and the meal planner. nginx on a host publishes its apps by
name on ports 80 and 443 — port 80 redirects to HTTPS — and Pi-hole, on a
separate Raspberry Pi, resolves the names.

| Host     | Address         | Flake attr | Board           | Boot        | Runs                        |
| -------- | --------------- | ---------- | --------------- | ----------- | --------------------------- |
| `nuc121` | `192.168.1.121` | `.#nuc121` | Intel NUC7i7BNH | legacy BIOS | ISS tracker, nginx          |
| `nuc122` | `192.168.1.122` | `.#nuc122` | Intel NUC7i7BNH | legacy BIOS | nginx, whoami, meal planner |

- **Identity** — the `hosts` list in `flake.nix` is the one place a machine's
  hostname, domain, static address, gateway and disk device are declared.
  `hostname` and `domain` are applied by Nix; the address is not, because the
  boards reach the LAN over Wi-Fi and the passphrase stays out of the store.
  That is why a board that has just been installed has no network — see
  [The NUC itself](docs/networking.md#the-nuc-itself) and
  [Fresh install](docs/fresh-install.md#5-first-boot-get-on-the-network).
- **OS** — NixOS 26.11 (Zokor); the flake follows `nixos-26.11`.
- **Apps** — the ISS tracker at <https://isstracker.home.arpa>, whoami at
  <https://whoami.home.arpa> and the meal planner at
  <https://mealplanner.home.arpa>; see [Services](docs/services.md).
- **DNS** — names are `<app>.home.arpa` on every host, so the record is what
  says which machine answers. Pi-hole (`192.168.1.223`) serves them and is not
  managed here; one wildcard covers `nuc121`, and each app elsewhere needs one
  exact record. See
  [DNS](docs/networking.md#dns-one-wildcard-plus-one-record-per-app).
- **Secrets** — encrypted with sops and committed; decrypted at activation,
  each host with its own key. A reinstalled board generates a new host key, so
  its file has to be re-wrapped to it — see
  [Provisioning a board](#provisioning-a-board) and
  [Secrets](docs/secrets.md).

## Quick start

On the workstation, with SSH access to `manoj@nuc121`:

```bash
git clone https://github.com/manojmanivannan/nuc-nix
cd nuc-nix

just check nuc121    # evaluate that host's system, build nothing
just test            # eval-only access checks for every host
just deploy nuc121   # build and activate on the host, then pull the app image
curl --cacert ca/root.crt -sI https://isstracker.home.arpa  # 200 (wildcard + root)
```

Every recipe that targets a machine takes the host name as its argument. It
defaults to `nuc121`, so `just deploy` and `just deploy nuc121` are the same;
name the host explicitly when you mean `just deploy nuc122`. `just test` is
the exception: it checks every host in the flake.

`just`, `sops` and `nixos-rebuild-ng` are the only tools involved; if `just`
is missing, use `nix run nixpkgs#just -- <recipe>`. For prerequisites,
verifying a deploy, updating inputs and rolling back, see
[Deployment](docs/deployment.md). Adding a machine of your own is a checklist
in [Adding a host](docs/adding-a-host.md).

Provisioning a **blank disk** is a separate, destructive step that also covers
the first boot — host key, secrets, Wi-Fi and the first deploy:
[Fresh install](docs/fresh-install.md).

## Provisioning a board

The full guide is [Fresh install](docs/fresh-install.md); this is the shape of
it, because the ordering is the part that bites:

1. `git clone` the flake in the installer, then `disko` the target disk — that
   step is destructive and rewrites the whole device.
2. Change nothing about the secrets yet. A host key does not exist until the
   board boots, so they are wrapped afterwards; `nixos-install` asks for a root
   password to cross that gap, because carrying a 62-character age recipient to
   a machine with no mouse is worse than typing a password at the console.
3. `nixos-install --flake .#<host>`, reboot.
4. At the console, log in as `root` and join Wi-Fi with `nmtui` — `ipv4Address`
   in `flake.nix` is intent, and what delivers it is a DHCP reservation on the
   router, with the profile pinning Pi-hole as the resolver. Then, from the
   workstation, wrap the secrets to the key the disk actually has (the `nuc122`
   anchor shown; substitute the host you are installing):

   ```bash
   new=$(ssh nuc122 'sudo cat /etc/ssh/ssh_host_ed25519_key.pub' | nix run nixpkgs#ssh-to-age)
   sed -i '' -E "s|(&nuc122) age1[a-z0-9]+|\1 $new|" .sops.yaml   # BSD sed on macOS
   SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt nix run nixpkgs#sops -- updatekeys --yes secrets/nuc122.yaml
   ```

5. `just deploy <host>`, then `ssh <host> 'sudo passwd -l root'`.

Root SSH is **off** on purpose (`PermitRootLogin = "no"`,
`AllowUsers = [ "manoj" ]` in `modules/base.nix`): a root password is a console
bootstrap, never a network login. `manoj` authenticates with the keys in that
file from the first boot — no password needed — and passwordless sudo is
already on, so everything after the console step is done from the workstation.
Until the secrets are wrapped, `manoj` has no password at all
(`!` in `/etc/shadow`) and `/run/secrets-for-users` does not exist; that is the
signature of a stale recipient, not of a broken install.

## Repository layout

| Path                                       | Purpose                                                       |
| ------------------------------------------ | ------------------------------------------------------------- |
| `flake.nix`                                | The `hosts` list (each machine's identity and disk) and `nixosConfigurations.<host>`; pins nixpkgs, disko and sops-nix |
| `flake.lock`                               | Exact revisions of every input                                |
| `hosts/nuc121/configuration.nix`           | Only what is unique to that machine: module imports, boot disk, `stateVersion`, its services |
| `hosts/nuc121/hardware-configuration.nix`  | Generated by `nixos-generate-config`; mounts and swap live in `modules/disko-legacy-bios.nix` |
| `hosts/nuc122/configuration.nix`           | Only what is unique to that machine: module imports, boot disk, `stateVersion`, its services |
| `hosts/nuc122/hardware-configuration.nix`  | Copied from `nuc121` (same board); regenerate after first boot |
| `modules/base.nix`                         | Policy shared by every host: `manoj`, SSH, locales, nix settings, sudo, GC, journald, Avahi |
| `modules/nuc7i7bnh.nix`                    | What is true of the NUC7i7BNH board: thermald, fwupd, smartd, GRUB |
| `modules/disko-legacy-bios.nix`            | Legacy-BIOS disk layout, parameterized by `diskDevice` and the `homelab.disk.swapSize` option |
| `modules/docker.nix`                       | Docker daemon plus `manoj` in the `docker` group, for hosts that run a container |
| `modules/iss-tracker.nix`                  | iss-tracker service: pulls the published image, runs it, owns its Mapbox secret |
| `modules/whoami.nix`                       | whoami sample service on nuc122: a tiny echo container behind nginx |
| `modules/mealplanner.nix`                  | Meal planner on nuc122: SPA, API and PostgreSQL on one Docker network |
| `modules/reverse-proxy.nix`                | nginx ingress: the `homelab.ingress.apps` table of name → loopback port |
| `modules/tls.nix`                          | Trusts the private CA and points `security.acme` at it; gated by `homelab.tls.enable` |
| `modules/secrets.nix`                      | sops-nix wiring; each host reads `secrets/<name>.yaml`        |
| `.sops.yaml`                               | Which age keys may decrypt each file under `secrets/`         |
| `secrets/nuc121.yaml`                      | nuc121's secrets, encrypted to nuc121's host key               |
| `secrets/nuc122.yaml`                      | nuc122's secrets, encrypted to nuc122's host key               |
| `ca/`                                      | The private CA's public root certificate and what it is for    |
| `tests/access.nix`                         | Eval-only checks: SSH and user policy, the disko script, Docker and ingress where present, and one fleet-wide rule that no app name is declared twice |
| `justfile`                                 | `deploy`, `refresh`, `check`, `test`, `update`, `secrets`, `ca` |
| `docs/`                                    | The in-depth documents listed below                           |

## Documentation

| Document                                       | Covers                                                              |
| ---------------------------------------------- | ------------------------------------------------------------------- |
| [Deployment](docs/deployment.md)               | Prerequisites, `just deploy`, verification, updates, rollback      |
| [Networking and names](docs/networking.md)     | Pi-hole wildcard and per-app records, router/DHCP, nginx ingress   |
| [HTTPS and certificates](docs/tls.md)          | The private CA, the Pi ceremony, trusting the root, renewal and backup |
| [Services](docs/services.md)                   | The ISS tracker, whoami and the meal planner: images, secrets, shipping a change |
| [Secrets](docs/secrets.md)                     | sops-nix, recipients, editing, rotation, host-key changes           |
| [Remote access](docs/access.md)                | SSH policy, the `manoj` account, access checks, lockout recovery    |
| [Fresh install](docs/fresh-install.md)         | Disk layout, re-provisioning with disko, host key and secrets, first boot and Wi-Fi |
| [Adding a host](docs/adding-a-host.md)         | Checklist for a new board: identity, address, secrets, first deploy |
| [Operations](docs/operations.md)               | Garbage collection, firmware, SMART, journald                       |
| [Troubleshooting](docs/troubleshooting.md)     | Symptom → cause and fix, including a board that boots offline       |
| [Design notes](docs/design.md)                 | Why the setup looks like this, and what is deliberately absent      |

## Ground rules

- **Policy is shared, hosts stay thin.** Anything true of every board — the
  `manoj` account, SSH, locales, nix settings, housekeeping — lives in
  `modules/`; `hosts/<name>/configuration.nix` holds only what differs.
  Adding a board should be a flake entry and a thin config, not a copy of the
  policy.
- **Apps are named, not numbered.** A service is reachable as
  `<name>.home.arpa` over HTTPS through nginx on 443, never as `<ip>:<port>`.
  The suffix is the same on every host: DNS decides which machine answers a
  name, so an app name may not be declared twice. Port 80 redirects to HTTPS
  and carries the ACME challenge.
- **Certificates are private, not public.** `home.arpa` is special-use, so no
  public CA will issue for it; step-ca on the Pi signs every certificate, and
  its public root (`ca/root.crt`) is what clients trust. The root key stays on
  the Pi, and losing `/etc/step-ca` means re-trusting every device — see
  [HTTPS and certificates](docs/tls.md).
- **Containers publish on loopback only.** Docker's port publishing bypasses
  the NixOS firewall, so a container bound to `0.0.0.0` is exposed to the LAN.
  `modules/reverse-proxy.nix` is the single ingress point.
- **Secrets are encrypted at rest.** No plaintext secret is in git or the Nix
  store; values are decrypted at activation by sops-nix. Each host's file is
  encrypted to that host's own key, so one board cannot read another's, and
  the admin key in `.sops.yaml` is what edits either. See
  [Secrets](docs/secrets.md).
- **Nothing secret goes in the store.** The Wi-Fi passphrase and the address
  live on a NetworkManager profile on the host's disk — or, for the address, in
  a DHCP reservation on the router — which is also why a newly installed board
  starts offline.
- **Builds happen on the host.** `--build-host` keeps deploys fast and
  independent of the workstation's store.
- **Docker without sudo is root-equivalent.** On a host that runs a
  container, `manoj` is in the `docker` group so it can be inspected without
  `sudo` — but only for inspection; workloads belong in Nix.

Each rule has a longer rationale in [Design notes](docs/design.md).
