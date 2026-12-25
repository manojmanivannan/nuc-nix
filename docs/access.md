# Remote access

## SSH policy

SSH is key-only:

| Setting                        | Value              |
| ------------------------------ | ------------------ |
| `PasswordAuthentication`       | `false`            |
| `KbdInteractiveAuthentication` | `false`            |
| `PermitEmptyPasswords`         | `false`            |
| `PermitRootLogin`              | `"no"`             |
| `AllowUsers`                   | `[ "manoj" ]`      |
| `X11Forwarding`                | `false`            |

`manoj` logs in with the ed25519 keys in `modules/base.nix`. They are the
same on every host: one account, shared policy. The account password exists
only as a console fallback (and is never used over SSH); it comes from that
host's own `secrets/<host>.yaml`. See [Secrets](secrets.md).

Two assertions in `modules/base.nix` stop evaluation if the account loses
its authorized key or its password hash, since either would leave a host
reachable only from the console.

`manoj` is in `networkmanager` and `wheel` everywhere. `docker` is added by
`modules/iss-tracker.nix`, so only a host that runs the container has it —
and that group is root-equivalent, which is why it is granted next to the
decision to run Docker rather than in the shared policy. It exists so the
container can be inspected without `sudo`. See
[Design notes](design.md#docker-without-sudo-means-root-equivalent).

## Passwordless sudo

`security.sudo.wheelNeedsPassword = false` is deliberate: it is what makes
unattended remote activation work, and `manoj` is already a trusted user.
Remove it and pass `-S` to `nixos-rebuild` if you would rather type a password.

## Access checks

`tests/access.nix` evaluates **every host** in the flake and asserts the
remote-access surface: the sshd settings above, and that `manoj` has a key
and a sops-managed password. Checks for an optional service run only on hosts
that enable it — on a host running the tracker, that the container is
reachable only through nginx and that the ingress vhost and catch-all exist;
on a host running nginx, that port 80 is open, and — when `homelab.tls.enable`
is set — that 443 is open too. The TLS checks also require every app vhost to
force HTTPS and request a certificate, the `_` vhost to refuse the handshake,
the ACME server to point at the private CA, and the CA's root to be in the
trust store. A host that serves nothing only has to satisfy the shared policy.

```bash
just test
# same as
nix eval --impure --json --expr 'import ./tests/access.nix {}'
```

Nothing is built and no host is involved. A failure names the host it came
from. Evaluating each NixOS configuration also runs every `assertions` entry,
so a misconfigured host fails here before anything is deployed.

## Locked out

Use the console. Boot an older generation if needed; generations built before
the change still allow password login. Then fix the config and deploy again.
If no password works at all — a board that has just been installed, whose
secret did not decrypt — the console is closed too: see
[First boot](troubleshooting.md#first-boot).

To avoid it in the first place, always test a change from a fresh second
connection before closing the one you have (shown for `nuc121`; use the host
you changed):

```bash
ssh -o BatchMode=yes manoj@nuc121 true
```
