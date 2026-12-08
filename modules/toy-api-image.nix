# A minimal Docker image built by Nix (dockerTools), not by a Dockerfile.
# Because `just deploy` passes `--build-host manoj@nuc121`, this derivation
# is built on the NUC itself, then loaded into the host's Docker via
# oci-containers' imageFile support.
#
# The app reads /run/secrets/toy-api-key, a file sops-nix decrypted with the
# host's SSH key, bind-mounted read-only into the container at runtime — so
# the secret never lives inside the image.
{
  pkgs,
  ...
}:

let
  python = pkgs.python3.withPackages (p: [
    p.fastapi
    p.uvicorn
  ]);

  app = pkgs.writeTextDir "app/app.py" ''
    from pathlib import Path

    from fastapi import FastAPI

    app = FastAPI()


    @app.get("/")
    def root():
        key = Path("/run/secrets/toy-api-key").read_text().strip()
        return {"secret": key, "note": "decrypted on the NUC by sops-nix"}
  '';
in
pkgs.dockerTools.buildImage {
  name = "toy-api";
  tag = "latest";

  copyToRoot = pkgs.buildEnv {
    name = "toy-api-root";
    paths = [
      python
      app
    ];
    pathsToLink = [ "/" ];
  };

  config = {
    WorkingDir = "/app";
    Cmd = [
      "${python}/bin/uvicorn"
      "app:app"
      "--host"
      "0.0.0.0"
      "--port"
      "8000"
    ];
  };
}
