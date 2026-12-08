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

    # ISS tracker: mapbox token read at render time by the iss-tracker
    # container through the MAPBOX_TOKEN env var (modules/iss-tracker.nix).
    # The image runs as UID 10001 (see the Dockerfile in the app repo), so the
    # file is owned by that UID; otherwise the read-only bind mount would be
    # unreadable inside the container.
    secrets."mapbox-token" = {
      uid = 10001;
      mode = "0400";
      # Restart the container when the secret value changes. The docker
      # backend prefixes the container name: the unit is docker-iss-tracker.
      restartUnits = [ "docker-iss-tracker.service" ];
    };
  };
}
