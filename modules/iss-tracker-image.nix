# A Docker image built by Nix (dockerTools), not by a Dockerfile, of the
# liveisstracker-streamlit app — the same pattern the toy-api demo used.
#
# Because `just deploy` passes `--build-host manoj@nuc121`, this derivation
# is built on the NUC itself, then loaded into the host's Docker via
# oci-containers' imageFile support.
#
# Dependencies come from nixpkgs, so there is no pip install at build time:
# basemap drags in matplotlib/data (needed for the orthographic globe), and
# mysql-connector is required for the upstream code to import even when no
# database is reachable — in which case it logs and continues without DB
# persistence.
{
  pkgs,
  liveisstracker,
  ...
}:let
  python = pkgs.python3.withPackages (p: [
    p.streamlit
    p.plotly
    p.basemap
    p.basemap-data
    p.geopy
    p.numpy
    p.mysql-connector
    p.pytz
    p.python-dateutil
  ]);

  # Copy the flake-pinned app source into /app, from where streamlit runs
  # `track_iss.py` (its sibling packages — issTrack, PlotMap, mylogger,
  # dbsql — are imported relative to the working directory).
  app = pkgs.stdenvNoCC.mkDerivation {
    name = "iss-tracker-src";
    src = liveisstracker;

    # Upstream code was written for old matplotlib, which accepted scalars
    # in plot()/set_data(); matplotlib >= 3 requires sequences ("x must be
    # a sequence"). Wrap the ISS point coordinates in lists. Upstream fix
    # pending; drop this patch once it lands.
    postPatch = ''
      substituteInPlace PlotMap/MapBasePlot.py \
        --replace-fail "self.m.plot(x_pt, y_pt,'bo')[0]" \
                       "self.m.plot([x_pt], [y_pt],'bo')[0]" \
        --replace-fail "self.point.set_data(x_pt,y_pt)" \
                       "self.point.set_data([x_pt],[y_pt])"
    '';

    installPhase = ''
      mkdir -p $out/app
      cp -r --no-preserve=mode . $out/app/
    '';
  };
in
pkgs.dockerTools.buildImage {
  name = "iss-tracker";
  tag = "latest";

  copyToRoot = pkgs.buildEnv {
    name = "iss-tracker-root";
    paths = [
      python
      app
      # CA bundle: geopy/requests talk HTTPS to nominatim.openstreetmap.org.
      # Without it the container has no /etc/ssl/certs and every TLS verify
      # fails with "unable to get local issuer certificate".
      pkgs.cacert
    ];
    pathsToLink = [ "/bin" "/app" "/etc" ];
  };

  config = {
    WorkingDir = "/app";
    # All state the app writes (matplotlib cache, ~/.streamlit) goes to
    # /tmp; the container filesystem is otherwise read-only-ish store paths.
    Env = [
      "PATH=${python}/bin"
      "HOME=/tmp"
      "MPLCONFIGDIR=/tmp/mplconfig"
      "XDG_CACHE_HOME=/tmp/cache"
      "STREAMLIT_BROWSER_GATHER_USAGE_STATS=false"
      # nixpkgs' certifi is patched to key off these; point them at the
      # bundle brought in by pkgs.cacert above (nss-cacert ships
      # ca-bundle.crt, not ca-certificates.crt).
      "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
      "NIX_SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
      # The app reads open(token_file).read(); the mounted sops secret's
      # path is passed in, not the secret value.
      "MAPBOX_TOKEN=/run/secrets/mapbox-token"
    ];
    Cmd = [
      "${python}/bin/streamlit" "run" "track_iss.py"
      "--server.port=8501"
      "--server.address=0.0.0.0"
      "--server.headless=true"
    ];
  };
}
