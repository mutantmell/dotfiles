# TODO(#354): Remove this file and flux-adoption.py after fallback ends.
# Opt-in rehearsal for the current community release. No live cluster access.
{pkgs}: let
  inherit (pkgs) lib;
  inherit (pkgs.mmell.lib) oci;
  inherit (pkgs.mmell.lib.data.cluster) charts flux;
  inherit (flux) rehearsal;
  inherit (import ../../kubernetes {inherit pkgs;}) render op;
  inherit (import ../lib/flux-images.nix {inherit pkgs;}) fixture download images preloads;
  baseline = {
    services.k3s.autoDeployCharts.flux2 =
      charts.flux2
      // {
        targetNamespace = "flux-system";
        createNamespace = true;
        values = {
          imageAutomationController.create = false;
          # Preserve the historical typo so the reflector runs during adoption.
          imageReflectorController.create = false;
        };
      };
  };
  keep =
    (render {
      imports = [baseline];
      services.k3s.autoDeployCharts.flux2.values.crds.annotations."helm.sh/resource-policy" = "keep";
    }).flux2;
  # flux-cli uses a Docker manifest list, not an OCI index.
  cli = pkgs.dockerTools.pullImage (import ../../kubernetes/archive-pin.nix {
    imageName = oci.imageName flux.cli;
    imageDigest = flux.cli.digest;
    finalImageTag = "v${flux.version}";
    hash = rehearsal.cliHash;
  });
  pins = images // {image-reflector-controller = rehearsal.reflector;};
  # Verify the community tags before importing candidate images under them.
  # Include the tagged reference in the cache key even when the digest is unchanged.
  verifyTag = name: tag: let
    image =
      if name == "flux-cli"
      then flux.cli
      else pins.${name};
    ref = "${oci.imageName image}:${tag}";
  in
    pkgs.runCommand "baseline-${name}-${builtins.hashString "sha256" ref}.json" {
      nativeBuildInputs = [pkgs.skopeo pkgs.cacert];
      impureEnvVars = lib.fetchers.proxyImpureEnvVars;
      outputHashAlgo = "sha256";
      outputHash = lib.removePrefix "sha256:" image.digest;
    } ''
      skopeo inspect --retry-times 3 --raw ${lib.escapeShellArg "docker://${ref}"} > "$out"
    '';
  layouts =
    preloads
    // {
      image-reflector-controller = download "image-reflector-controller" rehearsal.reflector rehearsal.reflectorHash;
    };
in
  pkgs.testers.runNixOSTest {
    name = "flux-adoption";
    nodes.machine = {
      imports = [../lib/test-minimal-base.nix baseline];
      system.extraDependencies = lib.mapAttrsToList verifyTag (rehearsal.tags // {flux-cli = "v${flux.version}";});
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 10240;
      };
      networking.firewall.trustedInterfaces = ["cni0" "flannel.1"];
      networking.dhcpcd.denyInterfaces = ["cni0" "flannel.*" "veth*"];
      services.k3s = {
        enable = true;
        package = pkgs.mmell.k3s;
        disable = ["traefik" "servicelb" "metrics-server" "local-storage"];
        images = [pkgs.mmell.k3s.airgap-images cli] ++ lib.mapAttrsToList (name: fixture pins.${name} (rehearsal.tags.${name} or "preloaded") name) layouts;
      };
      environment.etc = {
        "pilot/keep.yaml".source = keep.source;
        "pilot/operator.yaml".source = op.source;
        "pilot/flux-operator.tgz".source = op.package;
      };
    };
    testScript = ''
      ${builtins.readFile ../lib/flux-rbac.py}
      ${builtins.readFile ./flux-adoption.py}
      rehearse(machine, subtest, check_controller_binding, ${builtins.toJSON (lib.mapAttrs (_: oci.imageRef) pins)})
    '';
  }
