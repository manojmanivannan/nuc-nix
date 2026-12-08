# Secrets live encrypted in git and are decrypted by sops-nix at activation.
#
# The age recipient for this host is derived from its SSH host key, so the
# private key never leaves /etc/ssh. Editing requires an admin key listed in
# .sops.yaml: `sops secrets/nuc121.yaml`.
{ ... }:

{
  sops = {
    defaultSopsFile = ../secrets/nuc121.yaml;

    # Fail the build if a secret file does not match its recipients.
    validateSopsFiles = true;

    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

    # Written before users are created, so the login password exists on the
    # very first activation that introduces this secret.
    secrets."manoj-password".neededForUsers = true;

    # Toy demo: served at GET / by the toy-api container (modules/toy-api.nix).
    secrets."toy-api-key" = {
      mode = "0400";
      # Restart the container when the secret value changes.
      restartUnits = [ "toy-api.service" ];
    };
  };
}
