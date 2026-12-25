# Secrets

Secrets are committed encrypted with [sops](https://github.com/getsops/sops)
and decrypted at activation by sops-nix. No plaintext secret is in git or in
the Nix store.

## One file per host

Each machine has its own file, `secrets/<name>.yaml`. `makeSystem` in
`flake.nix` derives `sopsFile = ./secrets/<name>.yaml` from the host's `name`
and passes it as a `specialArg`; `modules/secrets.nix` uses it as
`defaultSopsFile`. A host therefore decrypts exactly one file — its own.

That is the point of the split. A shared file would have to list every host
as a recipient, so a compromised board could read every other board's
secrets. Per-host files keep each host's blast radius to itself; only the
admin key can read them all.

`modules/secrets.nix` also tells sops-nix to derive the host's age key from
`/etc/ssh/ssh_host_ed25519_key`, which only root can read. During activation
`sops-install-secrets` decrypts the file and writes each value to
`/run/secrets/<name>`. `manoj-password` is marked `neededForUsers`, so it is
written to `/run/secrets-for-users/manoj-password` before the account is
updated.

`validateSopsFiles = true` fails the build if a secret file does not match
its recipients.

## Recipients

`.sops.yaml` lists the age keys. There are two kinds:

- the admin key at `~/.config/sops/age/keys.txt` — how you edit any host's
  secrets from the workstation;
- one host key per machine, derived from that host's SSH host key.

Each file has its own `creation_rules` entry, because the rules are
first-match-wins and a single shared pattern would give every file every
host's recipient:

```yaml
creation_rules:
  - path_regex: secrets/nuc121\.yaml$
    key_groups: [{ age: [*admin, *nuc121] }]
  - path_regex: secrets/nuc122\.yaml$
    key_groups: [{ age: [*admin] }]   # add *nuc122 once the host key exists
```

Once each file is encrypted to its own host (see [Adding a host](#adding-a-host)
for the bootstrap, where the copy starts encrypted to its source), `nuc121`
can read `secrets/nuc121.yaml` and nothing else. It has no private key that
matches `secrets/nuc122.yaml`, so a bug or compromise on `nuc121` does not
expose the second board's secrets, and rotating one host's key does not
require re-encrypting the other's file.

**Back up `~/.config/sops/age/keys.txt`.** It is the only copy of the admin
key. Without it, secrets can only be decrypted by their host, and a host
reinstall would lock them away permanently.

## Edit a secret

```bash
just secrets nuc121
# same as
nix run nixpkgs#sops -- secrets/nuc121.yaml
```

`just secrets` takes the host like every other recipe and defaults to
`nuc121`. `sops` decrypts to a temporary file, opens `$EDITOR`, and
re-encrypts on save. It is not installed on the workstation; the recipe runs
it through nixpkgs.

## Add a secret

1. Add the key and value to the host that needs it with `just secrets <host>`.
2. Declare it next to its consumer. A single service's secret belongs in that
   service's module (the ISS tracker's `mapbox-token` is in
   `modules/iss-tracker.nix`); only what every host needs belongs in
   `modules/secrets.nix`:

   ```nix
   sops.secrets."some-token" = { };
   # readable only by root unless you set owner/group/mode
   ```

3. Use `config.sops.secrets."some-token".path` where the service needs it.

Services that read a secret once at start need a restart when it changes; add
`restartUnits` as `mapbox-token` does.

## Compose a value

Some secrets are read as part of a larger value rather than from a file of
their own. The meal planner's database password is both `POSTGRES_PASSWORD`
and a piece of the API's `DATABASE_URL`, so `modules/mealplanner.nix` builds
one env file with `sops.templates` and `config.sops.placeholder`:

```nix
sops.templates."mealplanner.env".content = ''
  POSTGRES_PASSWORD=${config.sops.placeholder."mealplanner-db-password"}
  DATABASE_URL=postgresql+asyncpg://mealplanner:${config.sops.placeholder."mealplanner-db-password"}@db:5432/mealplanner
'';
```

The rendered file lands at `/run/secrets/rendered/mealplanner.env` — take the
path from the template's `.path` — and the containers read it with
`environmentFiles`. Do not pass the same values in `environment`: that copies
them into the world-readable Nix store. `restartUnits` on the template names
what restarts when the secret changes. A value a database applies only at
first initialisation cannot be rotated this way — the meal planner's password
needs an `ALTER USER`, described in
[Services](services.md#the-database-password).

## Change the login password

The password is per host too: `manoj-password` lives in each host's own file,
so the two boards can have different console fallbacks. Set the hash in the
file for the host you mean and deploy that host:

```bash
nix run nixpkgs#mkpasswd -- -m yescrypt
# paste the $y$... hash into: just secrets nuc121
just deploy nuc121
```

The hash is reapplied on every activation, so `passwd` changes are reverted by
the next switch — rotate it through sops.

## Host reinstall or new SSH host key

This always follows a re-provision of a host, including a disko fresh
install — see [Fresh install](fresh-install.md). The host recipient changes
with the host key, so that host's existing ciphertext can no longer be read.
The other host's file is unaffected.

```bash
# 1. derive and record the new recipient for this host
ssh manoj@nuc121 'cat /etc/ssh/ssh_host_ed25519_key.pub' \
  | nix run nixpkgs#ssh-to-age

# 2. update the `nuc121` entry under `keys:` in .sops.yaml

# 3. re-encrypt that host's file for the new recipient
nix run nixpkgs#sops -- updatekeys secrets/nuc121.yaml
```

`updatekeys` re-encrypts the file to whatever its `creation_rules` entry now
lists, which is why the key has to be in the rule as well as under `keys:`.
Run `ssh-keygen -R nuc121` on the workstation too, so the new host key is
accepted.

If the secrets are unrecoverable and the admin key is lost, boot the host,
read/derive its key as root, and decrypt from there.

## Adding a host

`secrets/nuc122.yaml` was created by copying `secrets/nuc121.yaml` and
changing the values. A copy is the easiest bootstrap, but it starts encrypted
to the *source* host, so it is only a placeholder until it is re-encrypted
for the new one:

1. Add a per-file rule for `secrets/<name>.yaml`, initially admin-only — the
   host key does not exist yet (see the ordering note below).
2. Copy an existing file and set its values with `just secrets <name>`.
3. After the host key exists, derive the recipient, add `&<name>` under
   `keys:`, add `*<name>` to that file's rule, and re-encrypt:

   ```bash
   ssh manoj@nuc122.local 'cat /etc/ssh/ssh_host_ed25519_key.pub' \
     | nix run nixpkgs#ssh-to-age
   nix run nixpkgs#sops -- updatekeys secrets/nuc122.yaml
   ```

Until step 3 is done, the host cannot decrypt its file and activation fails
with `failed to decrypt`. The complete checklist is in
[Adding a host](adding-a-host.md).

### Fresh-host host-key ordering

The recipient is derived from the SSH host key, and the machine generates that
key on its first boot — which is also its first activation. Nothing can be
encrypted to a host that does not exist yet, so the first generation is
installed with a root password rather than with secrets:

1. Install without `--no-root-passwd`, so `nixos-install` asks for one.
2. Log in at the console as `root` and get the board onto the network.
3. From the workstation, derive the recipient over SSH, add it to `.sops.yaml`,
   run `updatekeys`, and `just deploy` — the deploy is what gives `manoj` its
   password, after which root can be locked again.

Nothing is typed or copied at the console, because the host key is read over
SSH from the workstation.
[Fresh install](fresh-install.md#3-secrets-for-the-first-boot) has the commands.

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
