# HTTPS for the services on this host, from a private CA.
#
# `home.arpa` is reserved for home networks (RFC 8375), so no public CA will
# issue for these names; a private one is the only way to serve them over TLS
# without renaming the namespace. The CA is step-ca on the Pi that runs Pi-hole
# (ca.<domain>:9000). That Pi is deliberately outside this flake, so its own
# setup — the root, the ACME provisioner, the leaf lifetime — is a one-off
# manual ceremony recorded in docs/tls.md. This module is only the client side.
#
# What it declares when enabled:
# - the CA's root certificate, committed to the repo at ca/root.crt, is trusted
#   host-wide (security.pki.certificateFiles), so curl and lego accept the CA
#   without -k. The root is public and safe to commit; the matching root key
#   never leaves the Pi, and losing it means a new root and re-trusting every
#   device.
# - security.acme points lego at that CA's ACME directory. The vhosts
#   themselves belong to modules/reverse-proxy.nix, which sets enableACME and
#   forceSSL per app when this option is on, so one certificate is issued per
#   app name.
#
# Keep the option off until ca/root.crt exists. The trust store is built from
# that path, and a path that is not there fails evaluation; `just ca` fetches
# the root from the Pi first (docs/tls.md), and the flag is flipped after that.
{ config, lib, ... }:

let
  cfg = config.homelab.tls;
in
{
  options.homelab.tls.enable = lib.mkEnableOption "HTTPS via the homelab step-ca";

  # Host and port of the CA; the ACME directory lives under it. Read from
  # config so it moves with the domain instead of being repeated per host.
  options.homelab.tls.caAddress = lib.mkOption {
    type = lib.types.str;
    default = "ca.${config.networking.domain}:9000";
    description = "step-ca's host:port; the ACME directory is served under it";
  };

  # The root is committed with the flake because every NUC and every client
  # needs it; only the root key stays behind on the Pi.
  options.homelab.tls.rootCertificate = lib.mkOption {
    type = lib.types.path;
    default = ../ca/root.crt;
    description = "the CA root to trust, fetched from the Pi and committed";
  };

  config = lib.mkIf cfg.enable {
    # Trust the homelab CA for every TLS client on the host, not just nginx:
    # curl, lego, and anything else that reads the system store.
    security.pki.certificateFiles = [ cfg.rootCertificate ];

    # A private ACME CA still needs the terms accepted, there is no email
    # contact to give it, and every certificate nginx requests from here on
    # comes from this directory rather than Let's Encrypt.
    security.acme.acceptTerms = true;
    security.acme.defaults.server = "https://${cfg.caAddress}/acme/acme/directory";
  };
}
