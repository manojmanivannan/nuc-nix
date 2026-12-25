# Eval-only checks for the remote-access surface of every host in the flake.
# Nothing is built and no booted host is involved, so this runs on the
# workstation:
#
#   nix eval --impure --json --expr 'import ./tests/access.nix {}'
#
# Evaluating a NixOS configuration also evaluates every `assertions` entry,
# so a misconfigured host fails here before anything is built or deployed.
#
# The shared SSH/user policy applies to every host. Checks for Docker, for
# loopback-only port publishing, for the ingress vhosts and for nginx run only
# where the relevant containers or apps exist, so a host that runs nothing is
# not asked to satisfy them. The TLS checks run only where `homelab.tls.enable`
# is set: a host that has not opted into HTTPS deliberately serves port 80
# alone, so 443, ACME and the CA root are not its business. Three checks are
# fleet-wide: because the apps share a single DNS suffix, no app name may be
# declared on two hosts; and the wildcard host's catch-all directory has to
# keep naming the hosts that actually declare each app it lists.
{ root ? ./.. }:

let
  flake = builtins.getFlake ("path:" + toString root);
  names = builtins.attrNames flake.nixosConfigurations;

  # Reads as "these checks apply when ..." at each call site.
  optional = cond: checks: if cond then checks else [ ];

  # Every host: the SSH policy and the one login account.
  sharedChecks =
    cfg:
    let
      sshd = cfg.services.openssh.settings;
      manoj = cfg.users.users.manoj;
    in
    [
      { name = "sshd rejects passwords"; ok = sshd.PasswordAuthentication == false; }
      { name = "sshd rejects keyboard-interactive"; ok = sshd.KbdInteractiveAuthentication == false; }
      { name = "sshd rejects empty passwords"; ok = sshd.PermitEmptyPasswords == false; }
      { name = "sshd refuses root login"; ok = sshd.PermitRootLogin == "no"; }
      { name = "sshd allows only manoj"; ok = sshd.AllowUsers == [ "manoj" ]; }
      { name = "sshd disables X11 forwarding"; ok = sshd.X11Forwarding == false; }
      { name = "manoj has an authorized key"; ok = manoj.openssh.authorizedKeys.keys != [ ]; }
      { name = "manoj's password comes from sops"; ok = manoj.hashedPasswordFile != null; }
    ];

  # The fresh-install path. `config.system.build.diskoScript` is what
  # `disko --flake .#<host>` evaluates, and it is not part of the system
  # closure, so nothing else here would notice it breaking: a bad module
  # argument in the disk layout fails only when someone is reinstalling.
  diskoChecks =
    cfg:
    [
      {
        name = "the disko script evaluates";
        ok = (builtins.tryEval (
          let script = cfg.system.build.diskoScript or null; in
          script != null && builtins.isString script.drvPath
        )).value;
      }
    ];

  # Checks that only make sense on a host running the given service. The
  # options below may be absent on a host that does not import the module, so
  # each one is read with an `or` default and the checks are gated on it.
  serviceChecks =
    cfg:
    let
      manoj = cfg.users.users.manoj;

      docker = cfg.virtualisation.docker.enable or false;
      containers = cfg.virtualisation.oci-containers.containers or { };
      # Containers that publish at least one port; the rest have no ingress
      # surface to check.
      publishingContainers =
        builtins.filter
          (name: (containers.${name}.ports or [ ]) != [ ])
          (builtins.attrNames containers);

      nginx = cfg.services.nginx.enable or false;
      virtualHosts = cfg.services.nginx.virtualHosts or { };
      ingressApps = cfg.homelab.ingress.apps or { };
      firewallPorts = cfg.networking.firewall.allowedTCPPorts or [ ];

      tls = cfg.homelab.tls.enable or false;
      acmeServer = cfg.security.acme.defaults.server or "";
      pkiFiles = cfg.security.pki.certificateFiles or [ ];
    in
    optional docker [
      {
        # Root-equivalent, but deliberate: the docker CLI should work without
        # sudo. See docs/design.md.
        name = "manoj can use docker without sudo";
        ok = builtins.elem "docker" manoj.extraGroups;
      }
    ]
    ++ map
      (name: {
        # Docker's DNAT rules bypass the NixOS firewall, so a published port on
        # anything but loopback is reachable from the LAN. Covers the ISS
        # tracker and any later container alike.
        name = "${name} publishes only on loopback";
        ok = builtins.all
          (port: builtins.match "127\\.0\\.0\\.1:.*" port != null)
          containers.${name}.ports;
      })
      publishingContainers
    ++ map
      (app: {
        # `homelab.ingress.apps.isstracker = 8501` becomes the vhost
        # `isstracker.<domain>`. The suffix is the host's networking.domain, so
        # the expected name can be reconstructed and matched exactly.
        name = "nginx fronts ${app} by name";
        ok = builtins.elem "${app}.${cfg.networking.domain}" (builtins.attrNames virtualHosts);
      })
      (builtins.attrNames ingressApps)
    ++ optional nginx [
      {
        # Without a default server nginx answers any unmatched Host with the
        # first vhost, so `demo.home.arpa` would load the dashboard.
        name = "unmatched host names get the index page, not the dashboard";
        ok =
          let v = virtualHosts."_" or null; in
          v != null && v.default && (v.locations or { }) == { };
      }
      {
        name = "port 80 is open for nginx";
        ok = builtins.elem 80 firewallPorts;
      }
    ]
    ++ optional tls (
      [
        {
          # Browsers upgrade to HTTPS first. With TLS on but 443 closed, the
          # navigation hangs or falls back and the app is never served over TLS,
          # even though DNS and port 80 are fine.
          name = "port 443 is open for nginx";
          ok = builtins.elem 443 firewallPorts;
        }
      ]
      ++ map
        (app: {
          # Without forceSSL the vhost keeps answering plain HTTP, and without
          # enableACME it has no certificate to answer 443 with; either way the
          # app is not actually served over HTTPS.
          name = "nginx serves ${app} over HTTPS only, with a CA certificate";
          ok =
            let v = virtualHosts.${"${app}.${cfg.networking.domain}"} or { }; in
            (v.forceSSL or false)
            && (v.enableACME or false)
            # The vhost flag is what asks for it; this is the certificate the
            # ACME module actually declared for the name.
            && builtins.hasAttr "${app}.${cfg.networking.domain}" (
              cfg.security.acme.certs or { }
            );
        })
        (builtins.attrNames ingressApps)
      ++ [
        {
          # rejectSSL gives the catch-all a 443 listener that refuses the
          # handshake, so a typo is never handed another vhost's certificate.
          name = "the catch-all rejects TLS";
          ok =
            let v = virtualHosts."_" or { }; in
            (v.rejectSSL or false) && (v.default or false);
        }
        {
          # Pointed anywhere but the Pi, lego cannot issue for a home.arpa name,
          # and the first sign of it is a renewal failing in 30 days.
          name = "ACME asks the homelab CA";
          ok = builtins.match "^https://ca\\.[^/]+:9000/acme/acme/directory$" acmeServer != null;
        }
        {
          # The CA's certificates are only trusted if its private root is in
          # this host's store; without it every app still trips a warning.
          # `pathExists` forces the path, so flipping TLS on before `just ca`
          # has fetched `ca/root.crt` fails here instead of at deploy time.
          name = "the homelab root is trusted";
          ok = (builtins.tryEval (builtins.all builtins.pathExists pkiFiles)).value;
        }
      ]
    );

  checksFor = name: sharedChecks flake.nixosConfigurations.${name}.config
    ++ diskoChecks flake.nixosConfigurations.${name}.config
    ++ serviceChecks flake.nixosConfigurations.${name}.config;

  # The namespace is flat: every host's apps live under the same
  # `<app>.<domain>`, and only DNS says which machine answers. An app name
  # declared on two hosts therefore has one reachable vhost and one dead one,
  # and the failure would show up as the wrong page rather than an error. This
  # is the one check that has to see every host at once.
  appsOn = host:
    builtins.attrNames (flake.nixosConfigurations.${host}.config.homelab.ingress.apps or { });
  appOwners = builtins.foldl' (
    acc: host:
    builtins.foldl' (
      acc: app: acc // { ${app} = (acc.${app} or [ ]) ++ [ host ]; }
    ) acc (appsOn host)
  ) { } names;
  duplicated = builtins.filter
    (app: builtins.length appOwners.${app} > 1)
    (builtins.attrNames appOwners);

  # The host that owns the DNS wildcard lists the names served elsewhere so its
  # catch-all page can answer an unknown name with the whole namespace. Each of
  # those entries is a second copy of a declaration that lives on another host,
  # so it can go stale — a name typed wrong, or left behind when an app moves
  # — and the page that is supposed to be the directory would offer a dead
  # link. Every entry must name an app some *other* host declares.
  directoryOn = host:
    flake.nixosConfigurations.${host}.config.homelab.ingress.directory or { };

  directoryChecks = builtins.concatMap (
    host:
    map (
      app:
      let
        other = (directoryOn host).${app};
        owners = appOwners.${app} or [ ];
      in
      {
        inherit host;
        name = "the catch-all directory lists ${app} on ${other}, which declares it"
          + (
            if builtins.elem other owners && other != host then
              ""
            else
              " (declared on: ${builtins.concatStringsSep ", " (if owners == [ ] then [ "no host" ] else owners)})"
          );
        ok = builtins.elem other owners && other != host;
      }
    ) (builtins.attrNames (directoryOn host))
  ) names;

  fleetChecks = directoryChecks ++ [
    {
      host = "fleet";
      name = "no app name is declared on two hosts"
        + (
          if duplicated == [ ] then
            ""
          else
            " (duplicated: "
            + builtins.concatStringsSep ", "
              (map (app: "${app} on ${builtins.concatStringsSep " and " appOwners.${app}}") duplicated)
            + ")"
        );
      ok = duplicated == [ ];
    }
  ];

  # Tag each check with the host so the failure message says which board broke.
  results = builtins.concatMap (
    name: map (check: check // { host = name; }) (checksFor name)
  ) names ++ fleetChecks;

  failed = builtins.filter (check: !check.ok) results;
in
if failed == [ ] then
  { ok = true; passed = builtins.length results; hosts = names; }
else
  throw (
    "access checks failed:\n"
    + builtins.concatStringsSep "\n" (
      map (check: "${check.host}: ${check.name}") failed
    )
  )
