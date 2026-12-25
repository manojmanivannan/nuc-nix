# Networking and names

Every service on a host is reached by name over HTTPS on 443, with port 80
redirecting to it. The names are flat — `<app>.home.arpa` — with no host in
them, so DNS alone decides which machine answers:

```
                          ┌─ isstracker.home.arpa ─▶ 192.168.1.121 ─▶ nginx :443 ─▶ 127.0.0.1:8501
LAN client ──DNS──▶ Pi-hole
                          └─ whoami.home.arpa     ─▶ 192.168.1.122 ─▶ nginx :443 ─▶ 127.0.0.1:8080
```

Three parts have to agree: Pi-hole's answer for the name, a vhost for that
name on the host the answer points at, and the loopback port the container
publishes on. Only the last two are managed by this flake. A deploy never
touches Pi-hole or the router.

## DNS: one wildcard plus one record per app

Pi-hole runs on a **separate Raspberry Pi** and is not managed by this flake.
It is the LAN resolver and the source of the local names; the NUCs are only
clients.

Two kinds of entry are used, and dnsmasq checks them in this order:

- **Named records** (`dns.hosts`, hosts-file form) answer one exact name and
  override everything else for it.
- **`address=` lines** answer a name *and everything under it*. A more
  specific domain beats a less specific one.

Pi-hole's Local DNS table is exact-match only — no wildcard or regex field —
because its regex engine applies to blocking decisions, not to the addresses
it returns. So the wildcard comes from dnsmasq's `address=` directive:

```bash
# On the Raspberry Pi. This replaces the whole list, so pass every line.
sudo pihole-FTL --config misc.dnsmasq_lines \
  '["address=/home.arpa/192.168.1.121"]'
```

That one line makes `nuc121` the default for the whole namespace: every name
that is not recorded separately — including names of apps it gains later —
resolves to `192.168.1.121`, where nginx picks the vhost from the `Host`
header. An app on `nuc121` therefore needs no DNS change at all.

Anything served by another host needs its own record, because nothing in the
name says it lives elsewhere:

```bash
# On the Raspberry Pi. dns.hosts is an array of hosts-file lines,
# "IP HOSTNAME [HOSTNAME ...]", and the setter replaces the whole array,
# so pass every line. The first line gives the CA its own name: the
# `address=/home.arpa/` wildcard would otherwise send it to nuc121.
sudo pihole-FTL --config dns.hosts \
  '["192.168.1.223 ca.home.arpa", "192.168.1.122 nuc122.home.arpa whoami.home.arpa mealplanner.home.arpa"]'
```

The first name on the line is what reverse lookups for that address answer
with, so list the host's own name first if that matters to you
(`"192.168.1.122 nuc122.home.arpa whoami.home.arpa"`); the address lookups work
for every name on the line either way.

`ca.home.arpa` needs an exact record because it is not an app on the wildcard
host: step-ca listens on the Pi at `192.168.1.223:9000`, and a wildcard answer
would point ACME clients at nginx on `nuc121`, where nothing speaks ACME. That
one record is what makes `https://ca.home.arpa:9000` work from a NUC — see
[HTTPS and certificates](tls.md).

Reading either key back prints it in a TOML-ish form,
`[ address=/home.arpa/192.168.1.121 ]` or the `dns.hosts` lines in brackets,
while the setter takes a JSON array. Copy the entries, not the brackets.

Both keys also exist in Settings → All settings → Misc & DNS and in
`/etc/pihole/pihole.toml` (`[misc] dnsmasq_lines`, `[dns] hosts`).

These setters are the only privileged step this file asks of the Pi, so it
carries a narrow sudoers drop-in, installed by hand because the Pi is not in
the flake:

```
# /etc/sudoers.d/010_manoj-nopasswd, mode 0440 root:root
manoj ALL=(root) NOPASSWD: /usr/bin/pihole-FTL, /usr/local/bin/pihole
```

`ssh manoj@pihole.local 'sudo -n pihole-FTL --config …'` therefore runs with
no prompt, and `sudo -n pihole reloaddns` — v6's replacement for
`restartdns` — is covered by the same rule if a change needs the resolver
reloaded. `systemctl` is deliberately absent, because passwordless
`systemctl` is passwordless root, so restarting the service still asks. A
NOPASSWD command also starts no 15-minute timestamp window, so the rule does
not widen to everything else once it is used. Reinstalling the Pi loses the
file, since nothing in the flake recreates it; `sudo rm` on it revokes the
grant.

The trade-offs run in opposite directions:

- Names on the default host are free and can never be forgotten.
- A name on any other host is one line of Pi-hole config, and forgetting it is
  the failure mode: the wildcard sends the name to `nuc121`, whose catch-all
  page (`_` in `modules/reverse-proxy.nix`) lists what *it* serves, so the app
  looks missing rather than misdirected.
- A typo also resolves: an undefined name under `home.arpa` returns the
  default host instead of failing with NXDOMAIN. The catch-all page makes that
  visible, so `demo.home.arpa` does **not** fall through to the dashboard the
  way it would with no default server.

Because that page answers every unknown name, it is the one a visitor sees
when looking for *anything* under `home.arpa`, so it lists every app — not just
the wildcard host's. A host cannot discover a sibling's apps, so each remote
name is declared a second time, on the wildcard host only:

```nix
# hosts/nuc121/configuration.nix. One line per app served elsewhere, mirroring
# that app's dns.hosts record; the link is built from the name and domain.
homelab.ingress.directory.whoami = "nuc122";
```

`tests/access.nix` fails if an entry names a host that does not declare that
app, or one that serves it itself, so the page cannot drift into dead links.

Because the namespace is flat, an app name may be declared on only one host.
Two hosts claiming `whoami.home.arpa` would leave one of them unreachable and
the mistake would show up as the wrong page, so `tests/access.nix` fails the
build if any name is declared twice.

### Verify DNS

```bash
dig +short isstracker.home.arpa  @192.168.1.223   # -> 192.168.1.121 (wildcard)
dig +short whoami.home.arpa      @192.168.1.223   # -> 192.168.1.122 (named record)
dig +short mealplanner.home.arpa @192.168.1.223   # -> 192.168.1.122 (named record)
dig +short ca.home.arpa          @192.168.1.223   # -> 192.168.1.223 (named record)
dig +short anything.home.arpa    @192.168.1.223   # -> 192.168.1.121 (wildcard)
```

If a name for a second host comes back as `192.168.1.121`, its `dns.hosts`
entry is missing.

`dig` only proves Pi-hole knows the name. To see which clients ask it, and so
whether the LAN is pointed at the Pi or at the router relaying for it:

```bash
ssh manoj@pihole.local "sudo -n pihole-FTL sqlite3 /etc/pihole/pihole-FTL.db \
  \"SELECT client, count(*) FROM queries WHERE timestamp > strftime('%s','now')-600 GROUP BY client;\""
```

Rows for `192.168.1.1` mean the router is relaying; device addresses mean the
device asked Pi-hole itself.

## The router

The router is a Linksys Smart Wi-Fi box, and it does not resolve anything: it
**relays** every query to Pi-hole. DHCP hands out only the router —
`192.168.1.1` as IPv4 option 6, and the same box over IPv6 as the RDNSS — and
the router forwards to `192.168.1.223`. Every device on the LAN therefore
resolves `home.arpa` names and gets filtering without being configured.

Its `Static DNS 1/2/3` fields under **Connectivity → Local Network → DHCP
Server** are not that DHCP option: on this firmware they set the router's own
resolver, which is the only reason the relay works. A lease taken minutes after
the fields were filled still arrived with `domain_name_server {192.168.1.1}`,
while the router answered `home.arpa` and returned `0.0.0.0` for ad domains.
The `Static DNS` fields under **Internet Settings** play no part.

Two consequences:

- Pi-hole sees one client. Every query arrives from `192.168.1.1`, so
  per-client statistics, client groups and per-client blocking cannot work, and
  the real origin of a query is lost.
- The names hang off a router field. If `Static DNS 1` falls back to `0.0.0.0`
  — a factory reset, a firmware update, someone switching it to Automatic —
  the router asks the ISP, `home.arpa` becomes NXDOMAIN, and the services
  disappear from every device that is not pointed at the Pi directly. Pi-hole
  itself keeps working throughout.

Nothing in this router's UI changes what DHCP clients are told, so per-client
visibility needs Pi-hole's own DHCP server: disable the router's and enable
Pi-hole's (Settings → DHCP/DNS → DHCP server), keeping the router as gateway.
That is a trade, not a free upgrade: the Pi then becomes the single source of
leases, and while it is down the LAN gets none. The default here is to keep the
router's DHCP and accept the relay.

The three fixed addresses sit inside the router's pool (`192.168.1.10–254`) and
need a DHCP reservation (**DHCP Reservations** on that same page) either way:
`192.168.1.223` for the Pi, `192.168.1.121` and `192.168.1.122` for the NUCs.
Without the Pi's, the router can lease its address to something else and the
whole house loses DNS.

- There is no public secondary resolver anywhere in the chain, so nothing
  bypasses filtering.
- If the Pi is down the router relays to nothing, so the LAN loses DNS whether
  clients point at the router or at the Pi.
- If names stop resolving after a firmware update, check `Static DNS 1` first,
  then any DNS rebind protection setting: it discards answers that carry a
  private address, which is every `home.arpa` answer here.

## The NUC itself

Each host's name, domain, address, gateway and disk are declared once, on its
entry in the `hosts` list in `flake.nix`:

```nix
{
  name = "nuc121";
  hostname = "nuc121";
  domain = "home.arpa";
  ipv4Address = "192.168.1.121";
  defaultGateway = "192.168.1.1";
  diskDevice = "/dev/nvme0n1";
}
{
  name = "nuc122";
  hostname = "nuc122";
  domain = "home.arpa";          # same suffix: the namespace is shared
  ipv4Address = "192.168.1.122";
  defaultGateway = "192.168.1.1";
  diskDevice = "/dev/nvme0n1";
}
```

`hostname` and `domain` are applied by Nix (`networking.hostName`,
`networking.domain`), and `domain` is also the suffix nginx builds its vhosts
from — there is one value, not two. The address is not applied by Nix: the
NUCs reach the LAN over Wi-Fi (`wlp58s0`), which NetworkManager owns, and
setting the address from Nix would mean putting the Wi-Fi passphrase in the
store. Instead a NetworkManager profile on each host carries its address,
applied imperatively — `toob-CB70F8` on `nuc121`, shown here. Find another
board's profile name with `nmcli con show`:

```bash
nmcli con mod toob-CB70F8 \
  ipv4.method manual \
  ipv4.addresses 192.168.1.121/24 \
  ipv4.gateway 192.168.1.1 \
  ipv4.dns "192.168.1.223 192.168.1.1" \
  ipv4.dns-search "home.arpa"
nmcli con up toob-CB70F8
```

A board whose router reserves its address does not need the manual method at
all: it takes the reserved lease, and the profile only pins the resolver —
`ipv4.dns` plus `ipv4.ignore-auto-dns yes`, the other half of
[step 5 of a fresh install](fresh-install.md#5-first-boot-get-on-the-network).

The profile survives reboots and rebuilds, and Wi-Fi credentials stay out of
the Nix store. `nmcli` needs a session, so a board with no cable and no working
console password gets the same settings written straight into
`/etc/NetworkManager/system-connections/` (root-owned, mode 0600) while the
installer has its disk mounted — see
[No cable](troubleshooting.md#no-cable-put-the-wi-fi-profile-on-the-disk).

The two records have to agree: the flake says what the address should be, the
profile is what takes effect, and Nix cannot check one against the other.
Re-run the command when the `hosts` entry changes. A wired board can carry its
address declaratively instead, since there is no passphrase to protect — see
[Adding a host](adding-a-host.md#5-give-it-a-static-address).

With `ipv4.method manual` the router's DNS setting never reaches the host,
because the address skips DHCP entirely, so the profile's `ipv4.dns` is the only
place the resolver is set (Pi-hole first, router as a fallback). A board on a
reserved lease is told only the router, which relays to the Pi; the profile
names Pi-hole itself and sets `ipv4.ignore-auto-dns yes`, so the host does not
depend on that relay.

## mDNS fallback

Each host also publishes `<hostname>.local` over mDNS (Avahi) — `nuc121.local`,
`nuc122.local`. It needs neither Pi-hole nor the router, and is a useful
fallback for SSH when DNS is broken.

## HTTPS ingress with nginx

`modules/reverse-proxy.nix` holds the ingress policy in one table, filled in
by each host's `configuration.nix`:

```nix
# hosts/nuc121/configuration.nix
homelab.ingress.apps.isstracker = 8501;
# homelab.ingress.apps.demo = 5173;
```

Each entry generates a vhost `<name>.<domain>` that proxies to
`127.0.0.1:<port>`, with WebSocket upgrades enabled, and — when
`homelab.tls.enable` is on — a certificate of its own. nginx terminates TLS on
443 and redirects port 80. The `_` vhost is the default server: it answers any
name that matches no app (a typo, the bare host name, the raw IP) with a page
listing the real ones — this host's apps, plus whatever
`homelab.ingress.directory` says is served elsewhere, labelled with that host.
Without it nginx would fall back to the first vhost and `demo.home.arpa` would
load an app. On 443 the same vhost refuses the TLS handshake (`rejectSSL`)
instead of serving that page, so an unknown name never borrows a real app's
certificate; `http://` still reaches it.

nginx is a native service, so unlike Docker's published ports it is subject to
the NixOS firewall. The module opens 80 and, when TLS is enabled, 443. Port 80
is not redundant: it serves the redirect and the ACME HTTP-01 challenge, which
step-ca validates by fetching
`http://<app>.home.arpa/.well-known/acme-challenge/...`. The CA itself is in
[HTTPS and certificates](tls.md).

### One flat namespace

Every host uses `domain = "home.arpa"`, so apps are `<app>.home.arpa`
everywhere and the DNS record is the only thing that says which machine serves
them. This keeps names short (`whoami.home.arpa`, not
`whoami.nuc122.home.arpa`), and keeps them stable if a service later moves to
another host. It also let TLS arrive without renaming anything: the
certificates are simply for names that already existed.

The cost is that DNS entries are per app rather than per host: the default
host keeps a wildcard, every other host needs one named record per app. The
alternative — a per-host suffix such as `nuc122.home.arpa` — buys one DNS line
per host instead, at the price of a suffix in every URL and a second namespace
to remember. With two hosts and a handful of apps, the per-app record is the
smaller thing to maintain.

A host that serves nothing needs no record at all; its `<hostname>.local` mDNS
name is enough.

### Adding an app

To add one on a host:

1. Publish its container on **loopback** —
   `ports = [ "127.0.0.1:<port>:<port>" ]`. Docker's DNAT rules bypass the
   NixOS firewall, so `0.0.0.0` publishing would expose the port directly.
2. Set `homelab.ingress.apps.<name> = <port>;` in that host's
   `configuration.nix` (a host serving its first app also imports
   `modules/reverse-proxy.nix`).
3. Make the name resolve to that host: nothing to do on `nuc121`, whose
   wildcard already answers every name; on any other host, add one `dns.hosts`
   record (above).
4. If the app is not on the wildcard host, add it to that host's
   `homelab.ingress.directory` (above), so the catch-all page offers the name
   instead of hiding it.

The 443 vhost, its certificate, the firewall and the catch-all page follow
from steps 1–2, so a deploy is all that is left. With TLS enabled the deploy
also asks the CA for a certificate named after the vhost, so the Pi has to be
reachable then; see [HTTPS and certificates](tls.md).

## Why `home.arpa`

RFC 8375 reserves `home.arpa` for home networks. Do **not** use a registered
domain such as `home.com`: names that are not defined locally would be
forwarded to public DNS and can resolve to the domain owner's records.
