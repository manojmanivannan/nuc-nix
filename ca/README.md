# The CA root

`root.crt` is the public root certificate of the private certificate
authority that signs every `<app>.home.arpa` certificate in this homelab. It
comes from the step-ca instance on the Raspberry Pi that runs Pi-hole, and was
fetched with the ceremony in [docs/tls.md](../docs/tls.md).

The file is public: a root certificate is what every client needs in order to
trust the CA, so committing it is intentional. The matching root **key** and
the intermediate password never leave the Pi, and neither goes in sops or git;
only the public root is committed.

The Pi is not managed by this flake. Its `/etc/step-ca` directory holds the
whole chain and is the thing to back up — losing it means a new root and
re-trusting every device. The ceremony, renewal and backup steps are in
[docs/tls.md](../docs/tls.md).
