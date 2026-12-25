# Troubleshooting

Commands and IPs below use `nuc121` as the example unless another host is
named; substitute the board you are working on. `nuc121` is the one that runs
the tracker and nginx today.

## Build and deploy

| Symptom | Cause and fix |
| --- | --- |
| `Path 'modules/...' is not tracked by Git` | New file not staged. `git add` it, then re-run. |
| `Failed assertions: ...` | A guard in `modules/base.nix` fired. Read the message; it names the account or key. |
| `unrecognised flag '--elevate'` | `nixos-rebuild-ng` on the workstation is older than 27. Use `--use-remote-sudo`. |
| `just: command not found` | Run `nix run nixpkgs#just -- deploy` (add the host, e.g. `-- deploy nuc122`, to target the other board), or install `just`. |
| `Unit nixos-rebuild-switch-to-configuration was already loaded` | A failed switch left its transient unit loaded. See [If a switch fails mid-way](deployment.md#if-a-switch-fails-mid-way). |

## Secrets

| Symptom | Cause and fix |
| --- | --- |
| `sops-install-secrets: ... failed to decrypt` on a deployed host | That host's key changed or `.sops.yaml` is stale. Re-derive and `sops updatekeys` its file — see [Host reinstall](secrets.md#host-reinstall-or-new-ssh-host-key). |
| `failed to decrypt` on `nuc122` (or any new host) | Its file is still admin-only: `nuc122.yaml` was bootstrapped before the board had a key. Derive the host recipient, add `&nuc122` under `keys:` **and** to its `creation_rules` entry, then `nix run nixpkgs#sops -- updatekeys secrets/nuc122.yaml` and deploy again. See [Adding a host](secrets.md#adding-a-host) and the [bootstrap ordering](adding-a-host.md#7-fresh-host-secrets-bootstrap). |
| `sops` reports no matching `creation_rules` for a host's file | `.sops.yaml` has no per-file rule for that host. Add one; the rules are first-match-wins, so a generic `secrets/.*` rule would give every file every recipient. |

## Container image

These only apply to a host that runs the tracker, `nuc121` today.

| Symptom | Cause and fix |
| --- | --- |
| `pull access denied ... liveisstracker-streamlit` | The GHCR package is private (the workflow only makes it linked to the repo). In GitHub → package settings, set visibility to public, or log the host in with `docker login ghcr.io`. |
| `just deploy nuc121` fails at the `docker pull` step | GHCR unreachable or the image was not published. Check the app repo's Actions tab; the old container keeps running until a pull succeeds. |
| Container still runs an old build after deploy | The pull succeeded but the image tag did not change (`latest` moves). Re-run `just refresh nuc121` and check `docker image inspect ghcr.io/...` on the host. |

## Host address

| Symptom | Cause and fix |
| --- | --- |
| The host still uses the old address after editing `ipv4Address` in `flake.nix` | Nix applies `hostname`/`domain`, not the address: the address lives on that host's NetworkManager profile (`toob-CB70F8` on `nuc121`). Re-run the `nmcli con mod` command from [The NUC itself](networking.md#the-nuc-itself) on the host, then `nmcli con up <profile>`. |
| Names resolve to the old address after the host moves | The Pi-hole entry still names the old address: the `address=/home.arpa/` wildcard for the default host, or a `dns.hosts` record for an app elsewhere. Update it — see [DNS](networking.md#dns-one-wildcard-plus-one-record-per-app) — as well as the profile above. |
| `app.home.arpa` reaches the wrong host (usually `nuc121`'s catch-all page) | There is no `dns.hosts` record for that name, so dnsmasq falls back to the broad `address=/home.arpa/` line. Add one exact record for the app; named records beat the wildcard. See [DNS](networking.md#dns-one-wildcard-plus-one-record-per-app). |

## Names and nginx

These assume `nuc121`; `whoami.home.arpa` on `nuc122` follows the same path,
substituting its own address and log source.

| Symptom | Cause and fix |
| --- | --- |
| `isstracker.home.arpa` does not resolve | The `address=/home.arpa/192.168.1.121` line is missing from Pi-hole's `misc.dnsmasq_lines`, or the client is not using Pi-hole. Test directly: `dig +short isstracker.home.arpa @192.168.1.223`. See [DNS](networking.md#dns-one-wildcard-plus-one-record-per-app). |
| An undefined name such as `demo.home.arpa` loads the dashboard | The catch-all `_` vhost is missing, which means nginx has no default server and answers with the first app. It is in `modules/reverse-proxy.nix`; deploy the switch, then reload: `sudo systemctl reload nginx`. |
| `http://isstracker.home.arpa` connection refused | nginx is down or the switch did not activate: `ssh manoj@nuc121 systemctl status nginx`. Port 80 must be in `allowedTCPPorts` (the module adds it). |
| Dashboard loads but stays "Connecting" | The WebSocket upgrade is missing. The vhost needs `proxyWebsockets = true`; `recommendedProxySettings` supplies the headers. |
| `http://192.168.1.121:8501` stopped working | Intended. The container binds `127.0.0.1:8501` and nginx is the only entry point. Use `http://192.168.1.121` or the name. |

## Access

The checks below apply to every host; the examples are `nuc121`.

| Symptom | Cause and fix |
| --- | --- |
| `PasswordAuthentication` still `yes` | The switch did not activate, or you are reading an old generation. Check `/run/current-system` on that host. |
| `lsblk: /dev/mapper/...` during GRUB update | Was os-prober noise; removed. If it returns, `useOSProber` is back on. |
