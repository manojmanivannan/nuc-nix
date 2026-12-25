# Troubleshooting

Commands and IPs below use `nuc121` as the example unless another host is
named; substitute the board you are working on. `nuc121` is the one that runs
the tracker and nginx today.

## First boot

The board has just been installed and rebooted, and nothing reaches it yet.

| Symptom | Cause and fix |
| --- | --- |
| `just deploy nuc122` stops with `ssh: connect to host 192.168.1.122 port 22: Operation timed out` | The board has no address. A fresh install carries no NetworkManager profile unless one was written during the install, and `ipv4Address` in `flake.nix` is not applied by Nix, so it comes up offline. With a cable, `ssh manoj@nuc122.local` works at once over the key; without one, the profile has to go on the disk — see [No cable](#no-cable-put-the-wi-fi-profile-on-the-disk). |
| The console rejects `manoj`'s password right after a fresh install | The password is written at activation from `secrets/<host>.yaml`. A rejected password means sops-nix did not decrypt that file and the account has no password, so this is not a forgotten password. See [If you cannot log in at all](#if-you-cannot-log-in-at-all). |

### No cable: put the Wi-Fi profile on the disk

NetworkManager keeps connections in `/etc/NetworkManager/system-connections`,
which is the host's own disk — so a profile written there while the installer
has the target mounted survives into the installed system and connects on the
first boot. Nothing needs to be rebuilt, and this also repairs a board that
was already installed: boot the installer USB, do **not** run disko, and:

```bash
sudo mount /dev/nvme0n1p1 /mnt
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

The SSID is case-sensitive and the `chmod 600` is required — NetworkManager
silently ignores a connection file that `root` does not own exclusively. For a
WPA3-only network replace `key-mgmt=wpa-psk` with `key-mgmt=sae`. A normal
install does not need this: [fresh install](fresh-install.md#5-first-boot-get-on-the-network)
joins the network at the console with `nmtui`, which writes the same profile.

If the password is broken too, set a temporary one in the same session, so a
wrong SSID does not leave you locked out of the console you would need to
diagnose it with:

```bash
sudo nixos-enter --root /mnt
passwd manoj
exit
sudo umount /mnt && sudo reboot
```

### If you cannot log in at all

SSH is the easy door when it is open: `services.openssh` accepts `manoj`'s
key, so a board that has an address needs no password at all — that is also
why the Wi-Fi repair above is enough to get back in on its own.

With no network either, the installer USB gives a root shell with no login —
`sudo nixos-enter --root /mnt` after mounting, as above. If the USB is not at
hand, the installed system will do the same: at the GRUB menu press `e` on the
default entry, append `rw init=/bin/sh` to the `linux` line, Ctrl-X to boot,
then `passwd manoj` and `reboot -f`.

Either way the password is written to `/etc/shadow` on the installed system,
so it survives the reboot. Activation only rewrites it from sops when the
secret decrypts — which is the thing that is broken here — so the temporary
password stays until secrets are fixed.

Then fix the cause from the workstation, once the board is on the network.
First see which key the disk actually holds:

```bash
ssh manoj@nuc122 'sudo cat /etc/ssh/ssh_host_ed25519_key.pub' | nix run nixpkgs#ssh-to-age
```

If that recipient is the `&nuc122` already in `.sops.yaml`, the installed
generation was built from a stale file and a deploy is enough. If it differs,
replace the entry under `keys:` and in the nuc122 `creation_rules` entry, then
re-wrap and deploy:

```bash
SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt \
  nix run nixpkgs#sops -- updatekeys --yes secrets/nuc122.yaml
just deploy nuc122
```

`nixos-rebuild --build-host` copies the working tree, so the re-wrapped file
does not need committing first. See
[Host reinstall or new SSH host key](secrets.md#host-reinstall-or-new-ssh-host-key).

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
| `systemctl status sops-install-secrets` says the unit does not exist | Not an error. `sops.useSystemdActivation` is off here (neither `systemd.sysusers` nor `services.userborn` is enabled), so secrets are installed by an activation script instead of a unit. Check the result rather than the unit: `ls /run/secrets /run/secrets-for-users`, and the boot journal for `decrypt`. |
| Only `/run/secrets/age-keys.txt` exists, and the account has no password | The keys were derived from the host key but the file did not decrypt: the host key is not one of its recipients. Re-derive and `sops updatekeys` — see [Host reinstall](secrets.md#host-reinstall-or-new-ssh-host-key). A `!` in the password field of `sudo getent shadow manoj` is the same fact seen from the account's side. |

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
| The board comes up with an address other than its `ipv4Address` | The router reservation is missing, or keyed to a different MAC (a reinstall keeps the MAC, a board swap does not). Compare `ip link show wlp58s0` on the board with the router's entry, or carry the address on the profile instead with `ipv4.method manual` — see [The NUC itself](networking.md#the-nuc-itself). |
| Pi-hole answers on the network but not from the board | The lease's DNS is in use: a reserved address still arrives with the router's resolver. Pin Pi-hole and drop the DHCP list with `nmcli con mod <profile> ipv4.dns "192.168.1.223 192.168.1.1" ipv4.ignore-auto-dns yes`, then `nmcli con up <profile>`. |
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
| A phone shows a certificate warning for `https://<app>.home.arpa`, while `curl --cacert ca/root.crt` from a computer succeeds | Port 443 now serves TLS, so the browser is complaining about a certificate it cannot verify, not about a missing port. The private CA's root is not installed on that phone; install `ca/root.crt` — see [Trusting the root](tls.md#trusting-the-root-on-devices). A name that matches no app is refused at the handshake and still falls back to `http://`; if a real app does not load after the root is installed, Chrome's **Settings → Privacy and security → Security → Always use secure connections** is on (or the site is HSTS-preloaded), and it has to be turned off or given an exception. |

## TLS and certificates

The CA itself is on the Pi and documented in
[HTTPS and certificates](tls.md); these are the failures seen at the NUC end.

| Symptom | Cause and fix |
| --- | --- |
| `systemctl status acme-<name>.<domain>` fails, or a certificate expires | The Pi is down or unreachable, or its clock has drifted. Existing certificates keep serving, so this is a warning before an outage; bring the Pi back, check `timedatectl` on it, then `ssh manoj@<host> 'sudo systemctl start acme-<name>.<domain>'`. |
| `ca.home.arpa` resolves to `192.168.1.121` | The exact `dns.hosts` record is missing and the wildcard answered. Add `192.168.1.223 ca.home.arpa` on the Pi and confirm with `dig +short ca.home.arpa @192.168.1.223` — see [DNS](networking.md#dns-one-wildcard-plus-one-record-per-app). |
| A browser warns that the certificate is untrusted | The root is not installed on that device. Install `ca/root.crt`; `curl --cacert ca/root.crt` supplies the same trust per command. See [Trusting the root](tls.md#trusting-the-root-on-devices). |
| A first deploy fails because nginx cannot find `fullchain.pem` | The certificate has not been issued yet. `ssh manoj@<host> 'sudo systemctl start acme-<name>.<domain>'`, then deploy again; later deploys are ordered without help. |
| Issuance fails with a DNS or connection error | step-ca cannot resolve the app name, so HTTP-01 has nothing to fetch. It must use Pi-hole — the Pi's own resolver, or `--resolver 127.0.0.1:53`. See [Renewal and backup](tls.md#renewal-and-backup). |

## Access

The checks below apply to every host; the examples are `nuc121`.

| Symptom | Cause and fix |
| --- | --- |
| `PasswordAuthentication` still `yes` | The switch did not activate, or you are reading an old generation. Check `/run/current-system` on that host. |
| `lsblk: /dev/mapper/...` during GRUB update | Was os-prober noise; removed. If it returns, `useOSProber` is back on. |
