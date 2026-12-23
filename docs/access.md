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

`manoj` logs in with the ed25519 keys in
`hosts/nuc121/configuration.nix`. The account password exists only as a
console fallback (and is never used over SSH); it comes from
`secrets/nuc121.yaml`. See [Secrets](secrets.md).

Two assertions stop evaluation if the account loses its authorized key or its
password hash, since either would leave a host reachable only from the
console.

`manoj` is in `networkmanager`, `wheel` and `docker`. The `docker` group is
root-equivalent; it exists so the container can be inspected without `sudo`.
See [Design notes](design.md#docker-without-sudo-means-root-equivalent).

## Passwordless sudo

`security.sudo.wheelNeedsPassword = false` is deliberate: it is what makes
unattended remote activation work, and `manoj` is already a trusted user.
Remove it and pass `-S` to `nixos-rebuild` if you would rather type a password.

## Access checks

`tests/access.nix` evaluates the configuration and asserts the remote-access
surface: the sshd settings above, that `manoj` has a key and a sops-managed
password, that the container is reachable only through nginx, that nginx has
the `isstracker` vhost and a catch-all, and that port 80 is open.

```bash
just test
# same as
nix eval --impure --json --expr 'import ./tests/access.nix {}'
```

Nothing is built and no host is involved. Evaluating the NixOS configuration
also runs every `assertions` entry, so a misconfigured host fails here before
anything is deployed.

## Locked out

Use the console. Boot an older generation if needed; generations built before
the change still allow password login. Then fix the config and deploy again.

To avoid it in the first place, always test a change from a fresh second
connection before closing the one you have:

```bash
ssh -o BatchMode=yes manoj@nuc121 true
```
