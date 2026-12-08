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

  checks = [
    { name = "sshd rejects passwords"; ok = sshd.PasswordAuthentication == false; }
    { name = "sshd rejects keyboard-interactive"; ok = sshd.KbdInteractiveAuthentication == false; }
    { name = "sshd rejects empty passwords"; ok = sshd.PermitEmptyPasswords == false; }
    { name = "sshd refuses root login"; ok = sshd.PermitRootLogin == "no"; }
    { name = "sshd allows only manoj"; ok = sshd.AllowUsers == [ "manoj" ]; }
    { name = "sshd disables X11 forwarding"; ok = sshd.X11Forwarding == false; }
    { name = "manoj has an authorized key"; ok = manoj.openssh.authorizedKeys.keys != [ ]; }
    { name = "manoj's password comes from sops"; ok = manoj.hashedPasswordFile != null; }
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
