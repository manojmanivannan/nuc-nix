# Troubleshooting

## Build and deploy

| Symptom | Cause and fix |
| --- | --- |
| `Path 'modules/...' is not tracked by Git` | New file not staged. `git add` it, then re-run. |
| `Failed assertions: ...` | A guard in `configuration.nix` fired. Read the message; it names the account or key. |
| `unrecognised flag '--elevate'` | `nixos-rebuild-ng` on the workstation is older than 27. Use `--use-remote-sudo`. |
| `just: command not found` | Run `nix run nixpkgs#just -- deploy`, or install `just`. |
| `Unit nixos-rebuild-switch-to-configuration was already loaded` | A failed switch left its transient unit loaded. See [If a switch fails mid-way](deployment.md#if-a-switch-fails-mid-way). |

## Secrets

| Symptom | Cause and fix |
| --- | --- |
| `sops-install-secrets: ... failed to decrypt` | Host key changed or `.sops.yaml` is stale. Re-derive and `sops updatekeys` — see [Host reinstall](secrets.md#host-reinstall-or-new-ssh-host-key). |

## Container image

| Symptom | Cause and fix |
| --- | --- |
| `pull access denied ... liveisstracker-streamlit` | The GHCR package is private (the workflow only makes it linked to the repo). In GitHub → package settings, set visibility to public, or log the host in with `docker login ghcr.io`. |
| `just deploy` fails at the `docker pull` step | GHCR unreachable or the image was not published. Check the app repo's Actions tab; the old container keeps running until a pull succeeds. |
| Container still runs an old build after deploy | The pull succeeded but the image tag did not change (`latest` moves). Re-run `just refresh` and check `docker image inspect ghcr.io/...` on the host. |

## Host address

| Symptom | Cause and fix |
| --- | --- |
| The host still uses the old address after editing `ipv4Address` in `flake.nix` | Only `hostname` and `domain` are applied by Nix; the address lives on the NetworkManager profile. Re-run the `nmcli con mod` command from [The NUC itself](networking.md#the-nuc-itself), then `nmcli con up toob-CB70F8`. |
| Names resolve to the old address after the host moves | Pi-hole's `address=/home.arpa/<ip>` line still names the old address. Update it — see [DNS](networking.md#dns-one-pihole-wildcard) — as well as the profile above. |

## Names and nginx

| Symptom | Cause and fix |
| --- | --- |
| `isstracker.home.arpa` does not resolve | The `address=/home.arpa/192.168.1.121` line is missing from Pi-hole's `misc.dnsmasq_lines`, or the client is not using Pi-hole. Test directly: `dig +short isstracker.home.arpa @192.168.1.223`. See [DNS](networking.md#dns-one-pihole-wildcard). |
| An undefined name such as `demo.home.arpa` loads the dashboard | The catch-all `_` vhost is missing, which means nginx has no default server and answers with the first app. It is in `modules/reverse-proxy.nix`; deploy the switch, then reload: `sudo systemctl reload nginx`. |
| `http://isstracker.home.arpa` connection refused | nginx is down or the switch did not activate: `ssh manoj@nuc121 systemctl status nginx`. Port 80 must be in `allowedTCPPorts` (the module adds it). |
| Dashboard loads but stays "Connecting" | The WebSocket upgrade is missing. The vhost needs `proxyWebsockets = true`; `recommendedProxySettings` supplies the headers. |
| `http://192.168.1.121:8501` stopped working | Intended. The container binds `127.0.0.1:8501` and nginx is the only entry point. Use `http://192.168.1.121` or the name. |

## Access

| Symptom | Cause and fix |
| --- | --- |
| `PasswordAuthentication` still `yes` | The switch did not activate, or you are reading an old generation. Check `/run/current-system`. |
| `lsblk: /dev/mapper/...` during GRUB update | Was os-prober noise; removed. If it returns, `useOSProber` is back on. |
