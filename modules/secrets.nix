# Secrets live encrypted in git and are decrypted by sops-nix at activation.
#
# One file per host: makeSystem passes `sopsFile = ./secrets/<name>.yaml` as a
# specialArg, so each machine decrypts only its own secrets. The age recipient
# for a host is derived from its SSH host key, so the private key never leaves
# /etc/ssh. Editing a host's file requires an admin key listed in .sops.yaml:
# `sops secrets/<host>.yaml`.
#
# Secrets that belong to a single service are declared next to that service
# (for example the ISS tracker's mapbox-token in modules/iss-tracker.nix), not
# here; this module holds only what every host needs.
{ sopsFile, ... }:

{
  sops = {
    defaultSopsFile = sopsFile;

    # Fail the build if a secret file does not match its recipients.
    validateSopsFiles = true;

    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

    # Written before users are created, so the login password exists on the
    # very first activation that introduces this secret.
    secrets."manoj-password".neededForUsers = true;
  };
}
