# HTTPS with a private CA

Every app is reached over HTTPS once the CA below is set up. `home.arpa` is
reserved for home networks ([RFC 8375](https://www.rfc-editor.org/rfc/rfc8375)),
and no public certificate authority will issue for a special-use name, so the
only way to get a browser-trusted certificate without renaming the namespace is
to run the authority yourself. The one here is
[step-ca](https://smallstep.com/docs/step-ca/) on the Raspberry Pi that runs
Pi-hole. The Pi is deliberately outside the flake, so its CA is a manual
ceremony documented here; the NUCs configure trust and renewal declaratively.

This is functional, not cosmetic: the meal planner is a single-page app, and
service workers, the clipboard and parts of Web Crypto exist only in a
[secure context](https://developer.mozilla.org/en-US/docs/Web/Security/Secure_Contexts).

## The design

```
browser ──TLS──▶ nginx :443 (cert from step-ca) ──HTTP──▶ 127.0.0.1:<port>
   │
   └─ http:// :80 redirects to https, and serves /.well-known/acme-challenge

step-ca (ca.home.arpa:9000) ──issues──▶ each NUC's security.acme (lego)
   └── HTTP-01 validates by fetching http://<app>.home.arpa/.well-known/...
```

nginx terminates TLS on 443 and proxies to the loopback port as before. Each
app vhost forces HTTPS, so `http://<app>.home.arpa` answers with a redirect.
The `_` catch-all, which answers every name that matches no app, gets a 443
listener that refuses the handshake (`rejectSSL`): an unknown name never
borrows another vhost's certificate, and its `http://` page still works.
Certificates are valid for 90 days and renewed by `security.acme`, whose
default server is `https://ca.home.arpa:9000/acme/acme/directory`; each NUC
trusts the CA through `security.pki.certificateFiles`. Port 80 stays open for
the redirect and for the HTTP-01 challenge, and each certificate is named
after its vhost, with a matching renewal unit (`acme-order-renew-<name>.<domain>`),
so a new app is a new certificate on the next deploy.

## On the Pi: the CA ceremony

The Pi is not in the flake, so this is the one part done by hand, once. It
ends with the CA's public root committed to the repository, which is what lets
every host and device trust it.

### Give the CA a name

`ca.home.arpa` needs an exact `dns.hosts` record. The `home.arpa` wildcard
points at `192.168.1.121`, so without the record the name resolves to
`nuc121`, where nginx has no CA; step-ca listens on the Pi at
`192.168.1.223:9000`. On the Pi:

```bash
# On the Raspberry Pi. dns.hosts replaces the whole array, so keep every
# existing line. The first line gives the CA its own name; the wildcard
# would otherwise claim it.
sudo pihole-FTL --config dns.hosts \
  '["192.168.1.223 ca.home.arpa", "192.168.1.122 nuc122.home.arpa whoami.home.arpa mealplanner.home.arpa"]'

dig +short ca.home.arpa @192.168.1.223   # -> 192.168.1.223, not .121
```

### Run `just ca`

```bash
just ca
# same as copying scripts/bootstrap-ca.sh to the Pi and running it under
# sudo over an ssh TTY; the script is idempotent, so a re-run repairs a
# partial one.
```

`just ca` copies `scripts/bootstrap-ca.sh` to the Pi and runs it with `sudo`,
asking SSH for a TTY so the prompt works. The script:

- installs `step` and `step-ca` for Debian 13 (trixie) arm64 from the
  projects' GitHub release tarballs (latest by default; pin with
  `STEP_CLI_VERSION`/`STEP_CA_VERSION`), verifying the published checksum when
  one is available;
- initialises the CA under `/etc/step-ca` with
  `--dns ca.home.arpa --address :9000` (the name goes on the certificate;
  listening on every interface avoids resolving it before the DNS record
  exists);
- passwords the intermediate key;
- adds an ACME provisioner that issues 90-day leaves and allows renewal after
  expiry (`--allow-renewal-after-expiry`);
- installs a systemd unit and starts it;
- sets the DNS record above;
- copies the root certificate to `~/homelab-ca-root.crt` on the Pi.

`step ca init` flags vary by version — the script uses the ones shown, and
`step ca init --help` on the Pi is the reference if yours rejects one.

Then fetch the root into the repository:

```bash
scp manoj@pihole.local:~/homelab-ca-root.crt ca/root.crt
```

Commit it: the flake copies a git repository by its index, so an untracked
root is not in the build. The file is public — see
[`ca/README.md`](../ca/README.md).

## Enabling TLS on a host

Import the module and turn the flag on in that host's configuration:

```nix
# hosts/nuc121/configuration.nix
imports = [
  ../../modules/tls.nix
];

homelab.tls.enable = true;
```

`modules/tls.nix` adds `ca/root.crt` to the system trust store and points
`security.acme` at the CA. `modules/reverse-proxy.nix` reads the same flag:
the app vhosts gain `enableACME` and `forceSSL`, the `_` vhost gains
`rejectSSL`, and 443 joins the firewall.

The flag starts **`false`** on a host until `ca/root.crt` exists. The module
evaluates the root's path, and a missing file fails evaluation, so a `true`
before the ceremony would break the build. Both hosts here have it on now; on
a fresh clone the root is already committed, so a new host only needs the
import, the flag, and a deploy. A host that predates the root fetches it with
`just ca` first.

## Rollout order

1. Run the ceremony and commit `ca/root.crt`.
2. Set `homelab.tls.enable = true` on both hosts and run `just test`.
3. Deploy **`nuc122` before `nuc121`**. `nuc121` owns the DNS wildcard, so its
   catch-all page is the directory for the whole namespace and, once TLS is
   on, it links every app over `https://` — including the two on `nuc122`.
   Bringing `nuc122` up first means those links already work; the other order
   leaves a window where the page offers connections that are refused.
4. Install `ca/root.crt` on phones and laptops
   ([below](#trusting-the-root-on-devices)).

## Trusting the root on devices

`ca/root.crt` is the public half of the CA. Install it as a trusted root in
the certificate store of every phone and laptop that should see a clean
padlock; browsers warn until they have it. The root key is different: it stays
on the Pi, is never committed, and is not needed on a client.

```bash
# macOS, from the repo root: add it to the system keychain as a trusted root
sudo security add-trusted-cert -d -r trustRoot \
  -k /Library/Keychains/System.keychain ca/root.crt

# iOS/iPadOS: AirDrop or email ca/root.crt, install the profile, then enable
# it under Settings → General → About → Certificate Trust Settings.
# Android: Settings → Security → Encryption & credentials → Install a
# certificate → CA certificate.
```

Firefox keeps its own store and asks separately; import `ca/root.crt` under
Settings → Privacy & Security → Certificates → View Certificates →
Authorities → Import.

For a command-line check without installing anything, pass the file to
`curl` — the verification section below does exactly that.

## Renewal and backup

`security.acme` runs a timer per certificate
(`acme-renew-<name>.<domain>.timer`) and renews when the leaf has less than 30
days left. Leaves last 90 days, so a
Pi outage costs no serving: the current certificate keeps working, and there
are roughly 60 days of slack before the timer has to succeed. Serving does not
depend on the Pi; issuance and renewal do. The ACME provisioner is created
with `--allow-renewal-after-expiry`, so even a leaf that lapsed during a
multi-week outage is re-issued as soon as the Pi is back — a restart, not a
new ceremony. The Pi's clock has to be right (ACME rejects a badly skewed
signer), and step-ca has to resolve the app names for HTTP-01, which is why
the Pi's own resolver matters.

The whole chain lives in `/etc/step-ca` on the Pi — that was the chosen
trade-off, and it makes the backup the important part:

```bash
# On the Pi; copy the archive somewhere off the machine.
sudo tar czf /root/step-ca-$(date +%F).tgz -C /etc step-ca
```

Losing that directory means a new root: every device trusts it again by hand
and every app gets a new certificate. The root key and the intermediate
password stay on the Pi — they never go in sops or git, and only the public
root is committed here.

## What is deliberately not done

- **No wildcard certificate.** Each app gets its own leaf, named after its
  vhost; the names are few and known ahead of time, so a wildcard adds no
  convenience. The catch-all refuses TLS for a name that matches nothing, so
  no certificate is presented there either.
- **No DNS-01.** Every name resolves to a host running nginx on port 80, so
  HTTP-01 is enough; DNS-01 would buy only a wildcard or names that never
  reach nginx.
- **No public CA.** `home.arpa` is special-use, so none would issue for it; a
  LAN-only namespace also has no business publishing a challenge to the
  internet.
- **No HSTS.** Locking a device to HTTPS before the CA root is installed in
  its store would make the warning impossible to click through — on a phone,
  that is unrecoverable without changing the browser's settings. The redirect
  is enough; add HSTS only once every client trusts the root.

## Verify

```bash
curl --cacert ca/root.crt -sI https://isstracker.home.arpa   # 200, trusted
curl -sI http://isstracker.home.arpa                         # 301 -> https
curl --cacert ca/root.crt -sI https://whoami.home.arpa
curl --cacert ca/root.crt -sI https://mealplanner.home.arpa

openssl s_client -connect isstracker.home.arpa:443 \
  -servername isstracker.home.arpa -CAfile ca/root.crt </dev/null
# -> "Verify return code: 0 (ok)"

curl -sI https://typo.home.arpa   # handshake rejected by the `_` vhost
curl -s  http://192.168.1.121 | head   # the catch-all page still answers

ssh manoj@nuc121 'systemctl list-timers "acme-*"'
```

An unknown name over `https://` fails at the handshake rather than loading
another app. A browser that auto-upgrades an `http://` navigation falls back
and reaches the catch-all page as it did before TLS; an explicit `https://`
typo simply fails. `http://192.168.1.121` has no name to certify, so it stays
on port 80.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| A certificate stops renewing (`systemctl status acme-<name>.<domain>` fails) | The Pi is down or unreachable, or its clock has drifted. Existing certificates keep serving; bring the Pi back, check `timedatectl` on it, then start the unit again. `--allow-renewal-after-expiry` means a leaf that lapsed meanwhile can still be re-issued. |
| `ca.home.arpa` resolves to `192.168.1.121` | The exact `dns.hosts` record is missing, so the wildcard answers. Add it as above and confirm with `dig +short ca.home.arpa @192.168.1.223`. |
| A browser warns that the certificate is not trusted | That device does not have `ca/root.crt` installed. See [Trusting the root on devices](#trusting-the-root-on-devices). |
| The first deploy fails because nginx wants `fullchain.pem` | The certificate has not been issued yet. `ssh manoj@<host> 'sudo systemctl start acme-<name>.<domain>'`, then deploy again; the module normally orders this without help. |
| Issuance fails with a DNS or connection error | step-ca cannot resolve the app name, so HTTP-01 has nothing to fetch. It has to use Pi-hole — the Pi's own resolver, or `--resolver 127.0.0.1:53`. |
