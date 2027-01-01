{
  system,
  pkgs,
  impermanence,
  lib,
  nixosConfigurations,
  homeConfigurations,
  formatting,
}: let
  isX86_64Linux = system == "x86_64-linux";
  # Force evaluation without making CI build the system or user environment.
  evalCheck = name: drv:
    builtins.seq drv.drvPath (pkgs.writeText name "ok\n");
in {
  # Keep direct package targets for VM drivers and the opt-in tests.
  packages = lib.optionalAttrs isX86_64Linux (import ./tests/x86_64.nix {
    inherit pkgs nixosConfigurations;
  });

  checks =
    (import ./tests {inherit pkgs lib nixosConfigurations;})
    // {
      inherit formatting;
    }
    // (lib.optionalAttrs isX86_64Linux {
      dev-machine-host-key =
        pkgs.runCommand "dev-machine-host-key" {
          nativeBuildInputs = [pkgs.openssh pkgs.jq pkgs.devpod];
          HOST_KEY = ./packages/dev-machine/host-key.sh;
        } ''
          bash ${./tests/lib/dev-machine-host-key.sh}
          touch "$out"
        '';
      flux-sops-onboarding =
        pkgs.runCommand "flux-sops-onboarding" {
          nativeBuildInputs = [pkgs.age pkgs.sops pkgs.passage pkgs.jq pkgs.gitMinimal];
          SETUP = ./scripts/setup-flux-secrets.sh;
        } ''
          bash ${./tests/lib/flux-sops-onboarding.sh}
          touch "$out"
        '';
      static-oci = import ./tests/lib/static-oci.nix {inherit pkgs;};
      kubernetes-ownership = import ./tests/lib/kubernetes-ownership.nix {inherit pkgs;};
      flux-bootstrap-guards = import ./tests/lib/flux-bootstrap-guards.nix {
        inherit pkgs;
        erebonia = nixosConfigurations.erebonia.config.services.k3s;
      };
      flux-bootstrap = (import ./tests/lib/cluster-dependencies.nix {inherit pkgs;}).bootstrapTest;
      k3s-node-persistence = import ./tests/modules/k3s-node-persistence.nix {inherit pkgs impermanence;};
      flux-upgrade = import ./tests/modules/flux-upgrade.nix {inherit pkgs;};
      update-flux = import ./tests/lib/update-flux.nix {inherit pkgs;};
      dev-machine-credentials =
        pkgs.runCommand "dev-machine-credentials" {
          nativeBuildInputs = [pkgs.gitMinimal pkgs.jq pkgs.tea pkgs.devpod];
          DEV_MACHINE_BODY = ./packages/dev-machine/dev-machine-body.sh;
          INSTALLER = ./packages/dev-machine/install-credentials.sh;
        } ''
          bash ${./tests/lib/dev-machine-credentials.sh}
          touch "$out"
        '';
      flux-static-oci = import ./tests/modules/flux-static-oci.nix {inherit pkgs;};
      woodpecker-integration = import ./tests/modules/woodpecker-integration.nix {inherit pkgs;};
      woodpecker-worker = import ./tests/lib/woodpecker-worker.nix {inherit pkgs;};
      woodpecker-admission = import ./tests/lib/woodpecker-admission.nix {
        inherit pkgs;
        inherit (import ./tests/lib/woodpecker-fixture.nix {
          inherit pkgs;
          images = import ./hosts/erebonia/k3s/woodpecker-images.nix {
            inherit pkgs;
            nixpkgs = null;
          };
        }) policies imageEnv;
      };
    })
    // (lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
      woodpecker-preloads = import ./tests/modules/woodpecker-preloads.nix {
        inherit pkgs;
      };
      cluster-dependencies = (import ./tests/lib/cluster-dependencies.nix {inherit pkgs;}).check;
      # The host evaluation excludes Angbar's standalone user profile.
      home-eval-angbar = evalCheck "home-eval-angbar" homeConfigurations."mutantmell@angbar".activationPackage;

      perses-dashboards =
        pkgs.runCommand "perses-dashboards-lint" {
          nativeBuildInputs = [pkgs.perses pkgs.gnutar pkgs.gzip];
        } ''
          plugins=$(mktemp -d)
          for t in ${pkgs.perses.pluginsArchive}/*.tar.gz; do
            name=$(basename "$t" .tar.gz)
            mkdir -p "$plugins/$name"
            tar -xzf "$t" -C "$plugins/$name"
          done
          percli lint -d ${./hosts/calvard/microvm/guests/tharbad/modules/dashboards} \
            --plugin.path "$plugins"
          touch $out
        '';
    })
    // (lib.mapAttrs' (name: host: let
        check = "host-eval-${name}";
      in
        lib.nameValuePair check (evalCheck check host.config.system.build.toplevel))
      nixosConfigurations);
}
