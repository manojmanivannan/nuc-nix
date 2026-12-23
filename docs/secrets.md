# Secrets

Secrets are committed encrypted with [sops](https://github.com/getsops/sops)
and decrypted at activation by sops-nix. No plaintext secret is in git or in
the Nix store.

## How it works

`modules/secrets.nix` points sops at `secrets/nuc121.yaml` and tells sops-nix
to derive the host's age key from `/etc/ssh/ssh_host_ed25519_key`, which only
root can read. During activation `sops-install-secrets` decrypts the file and
writes each value to `/run/secrets/<name>`. `manoj-password` is marked
`neededForUsers`, so it is written to `/run/secrets-for-users/manoj-password`
before the account is updated.

`validateSopsFiles = true` fails the build if a secret file does not match its
recipients.

## Recipients

`.sops.yaml` lists two age keys:

- the workstation key at `~/.config/sops/age/keys.txt` — how you edit secrets
  from the workstation;
- the host key, derived from the NUC's SSH host key.

**Back up `~/.config/sops/age/keys.txt`.** It is the only copy of the admin
key. Without it, secrets can only be decrypted by the host itself, and a host
reinstall would lock them away permanently.

## Edit a secret

```bash
just secrets
# same as
sops secrets/nuc121.yaml
```

`sops` decrypts to a temporary file, opens `$EDITOR`, and re-encrypts on save.
It is not installed on the workstation; `just secrets` runs it through
nixpkgs (`nix run nixpkgs#sops -- secrets/nuc121.yaml` does the same).

## Add a secret

1. Add the key and value with `just secrets`.
2. Declare it in `modules/secrets.nix` (or the host config):

   ```nix
   sops.secrets."some-token" = { };
   # readable only by root unless you set owner/group/mode
   ```

3. Use `config.sops.secrets."some-token".path` where the service needs it.

Services that read a secret once at start need a restart when it changes; add
`restartUnits` as `mapbox-token` does.

## Change the login password

Set `manoj-password` to a new yescrypt hash and deploy:

```bash
nix run nixpkgs#mkpasswd -- -m yescrypt
# paste the $y$... hash into: just secrets
just deploy
```

The hash is reapplied on every activation, so `passwd` changes are reverted by
the next switch — rotate it through sops.

## Host reinstall or new SSH host key

This always follows a re-provision of the host, including a disko fresh
install — see [Fresh install](fresh-install.md). The host recipient changes
with the host key, so the existing ciphertext can no longer be read:

```bash
# 1. derive and record the new recipient
ssh manoj@nuc121 'cat /etc/ssh/ssh_host_ed25519_key.pub' \
  | nix run nixpkgs#ssh-to-age

# 2. update the `nuc121` entry under `keys:` in .sops.yaml

# 3. re-encrypt the data key for the new recipient
nix run nixpkgs#sops -- updatekeys secrets/nuc121.yaml
```

Also run `ssh-keygen -R nuc121` on the workstation so the new host key is
accepted.

If the secrets are unrecoverable and the admin key is lost, boot the host,
read/derive its key as root, and decrypt from there.

## Decrypt by hand from the host

When activation fails on secrets, check decryption on the host:

```bash
sudo nix shell nixpkgs#ssh-to-age -c \
  ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key > /tmp/host.age
sudo chmod 644 /tmp/host.age
SOPS_AGE_KEY_FILE=/tmp/host.age nix shell nixpkgs#sops -c \
  sops --decrypt secrets/nuc121.yaml
rm -f /tmp/host.age
```
