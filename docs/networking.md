# Networking and names

Every service on the host is reached by name on port 80. That path has three
parts, and they have to agree:

```
LAN client ──DNS──▶ Pi-hole (192.168.1.223)     *.home.arpa ──▶ 192.168.1.121
                                                                      │
workstation ──ssh──▶ nuc121 (192.168.1.121)                         nginx :80
                                                                      │ Host header
                                                          ┌───────────┴───────────┐
                                                          ▼                       ▼
                                                  isstracker vhost          `_` catch-all
                                                          │
                                                  127.0.0.1:8501 (container)
```

1. **Pi-hole** answers every name under `home.arpa` with the NUC's address.
2. **The router** hands Pi-hole out as the DNS server over DHCP.
3. **nginx** on the NUC picks the vhost from the `Host` header.

Only the nginx side is managed by this flake. A deploy never touches Pi-hole
or the router.

## DNS: one Pi-hole wildcard

Pi-hole runs on a **separate Raspberry Pi** and is not managed by this flake.
It is the LAN resolver and the source of the local names; the NUC is only a
client.

Its Local DNS records are exact-match only: the table has no wildcard or regex
field, and Pi-hole's regex engine applies to blocking decisions, not to the
addresses it returns. Use dnsmasq's `address=` directive instead, which
answers a name and everything under it:

```bash
# On the Raspberry Pi. This replaces the whole list, so pass every line.
sudo pihole-FTL --config misc.dnsmasq_lines \
  '["address=/home.arpa/192.168.1.121"]'
```

The same key exists in Settings → All settings → Misc → `dnsmasq_lines` and in
`/etc/pihole/pihole.toml` (`[misc] dnsmasq_lines`).

One line covers every current and future app, because nginx selects the vhost
from the `Host` header; DNS never needs the individual names. The trade-off is
that a typo also resolves: an undefined name under `home.arpa` returns this
host instead of failing with NXDOMAIN. nginx then answers with its catch-all
page (`_` in `modules/reverse-proxy.nix`), which lists the real app names — so
`demo.home.arpa` does **not** fall through to the dashboard the way it would
with no default server.

### Verify DNS

```bash
dig +short isstracker.home.arpa @192.168.1.223   # -> 192.168.1.121
dig +short anything.home.arpa   @192.168.1.223   # -> 192.168.1.121
```

## The router

Point the router's DHCP DNS at the Pi's address (`192.168.1.223`) and leave
the secondary empty. Keep the router as the DHCP server; do not enable
Pi-hole's own DHCP server.

- `192.168.1.223` is inside the router's DHCP pool (`192.168.1.10–254`), so it
  must have a DHCP reservation — otherwise the router can hand it to another
  device and every client loses DNS.
- A public secondary resolver lets clients bypass filtering.
- If the Pi is down, every DHCP client loses DNS until it returns.

## The NUC itself

The host's name, domain, address and gateway are declared once, on its entry in
the `hosts` list in `flake.nix`:

```nix
{
  name = "nuc121";
  hostname = "nuc121";
  domain = "home.arpa";
  ipv4Address = "192.168.1.121";
  defaultGateway = "192.168.1.1";
}
```

`hostname` and `domain` are applied by Nix (`networking.hostName`,
`networking.domain`). The address is not: the NUC reaches the LAN over Wi-Fi
(`wlp58s0`), which NetworkManager owns, and setting the address from Nix would
mean putting the Wi-Fi passphrase in the store. Instead the NetworkManager
profile `toob-CB70F8` carries it, applied imperatively:

```bash
nmcli con mod toob-CB70F8 \
  ipv4.method manual \
  ipv4.addresses 192.168.1.121/24 \
  ipv4.gateway 192.168.1.1 \
  ipv4.dns "192.168.1.223 192.168.1.1" \
  ipv4.dns-search "home.arpa"
nmcli con up toob-CB70F8
```

The profile survives reboots and rebuilds, and Wi-Fi credentials stay out of
the Nix store. The two records have to agree: the flake says what the address
should be, the profile is what takes effect, and Nix cannot check one against
the other. Re-run the command when the `hosts` entry changes.

Because the static address skips DHCP, the router's DNS setting never reaches
this host; the profile's `ipv4.dns` is the only place its resolver is set
(Pi-hole first, router as a fallback).

## mDNS fallback

The NUC also publishes `nuc121.local` over mDNS (Avahi). It needs neither
Pi-hole nor the router, and is a useful fallback for SSH when DNS is broken.

## HTTP ingress with nginx

`modules/reverse-proxy.nix` holds the whole ingress policy in one table:

```nix
apps = {
  isstracker = 8501;
  # demo = 5173;
};
```

Each entry generates a vhost `<name>.<domain>` that proxies to
`127.0.0.1:<port>`, with WebSocket upgrades enabled. The `_` vhost is the
default server: it answers any name that matches no app (a typo, the bare host
name, the raw IP) with a page listing the real ones. Without it nginx would
fall back to the first vhost and `demo.home.arpa` would load an app.

nginx is a native service, so unlike Docker's published ports it is subject to
the NixOS firewall. Port 80 is added to `allowedTCPPorts` by the module; it is
the only open port.

### Adding an app

To add one:

1. Publish its container on **loopback** —
   `ports = [ "127.0.0.1:<port>:<port>" ]`. Docker's DNAT rules bypass the
   NixOS firewall, so `0.0.0.0` publishing would expose the port directly.
2. Add `<name> = <port>;` to `apps`.

That is the whole change. The `home.arpa` wildcard already answers any name,
the catch-all page picks the new name up on the next switch, and every app
shares nginx on port 80, so neither Pi-hole nor the firewall needs editing.

## Why `home.arpa`

RFC 8375 reserves `home.arpa` for home networks. Do **not** use a registered
domain such as `home.com`: names that are not defined locally would be
forwarded to public DNS and can resolve to the domain owner's records.
