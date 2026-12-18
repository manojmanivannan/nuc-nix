# Eval-only checks for the remote-access surface of nuc121. Nothing is built
# and no booted host is involved, so this runs on the workstation:
#
#   nix eval --impure --json --expr 'import ./tests/access.nix {}'
#
# Evaluating the NixOS configuration also evaluates every `assertions` entry,
# so a misconfigured host fails here before anything is built or deployed.
{ root ? ./.. }:

let
  flake = builtins.getFlake ("path:" + toString root);
  cfg = flake.nixosConfigurations.nuc121.config;
  sshd = cfg.services.openssh.settings;
  manoj = cfg.users.users.manoj;
  tracker = cfg.virtualisation.oci-containers.containers.iss-tracker;

  checks = [
    { name = "sshd rejects passwords"; ok = sshd.PasswordAuthentication == false; }
    { name = "sshd rejects keyboard-interactive"; ok = sshd.KbdInteractiveAuthentication == false; }
    { name = "sshd rejects empty passwords"; ok = sshd.PermitEmptyPasswords == false; }
    { name = "sshd refuses root login"; ok = sshd.PermitRootLogin == "no"; }
    { name = "sshd allows only manoj"; ok = sshd.AllowUsers == [ "manoj" ]; }
    { name = "sshd disables X11 forwarding"; ok = sshd.X11Forwarding == false; }
    { name = "manoj has an authorized key"; ok = manoj.openssh.authorizedKeys.keys != [ ]; }
    { name = "manoj's password comes from sops"; ok = manoj.hashedPasswordFile != null; }
    {
      # Root-equivalent, but deliberate: the docker CLI should work without
      # sudo. See the design note in README.md.
      name = "manoj can use docker without sudo";
      ok = cfg.virtualisation.docker.enable
        && builtins.elem "docker" manoj.extraGroups;
    }
    {
      name = "iss-tracker is reachable only through nginx";
      ok = tracker.ports == [ "127.0.0.1:8501:8501" ];
    }
    {
      name = "nginx fronts iss-tracker by name";
      ok = cfg.services.nginx.enable
        && builtins.hasAttr ("isstracker." + cfg.networking.domain)
          cfg.services.nginx.virtualHosts;
    }
    {
      # Without a default server nginx answers any unmatched Host with the
      # first vhost, so `demo.home.arpa` would load the dashboard.
      name = "unmatched host names get the index page, not the dashboard";
      ok = let v = cfg.services.nginx.virtualHosts."_"; in v.default && v.locations == { };
    }
    {
      name = "port 80 is open for nginx";
      ok = builtins.elem 80 cfg.networking.firewall.allowedTCPPorts;
    }
  ];

  failed = builtins.filter (c: !c.ok) checks;
in
if failed == [ ] then
  { ok = true; passed = builtins.length checks; }
else
  throw (
    "access checks failed: "
    + builtins.concatStringsSep ", " (map (c: c.name) failed)
  )
