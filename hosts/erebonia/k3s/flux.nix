{
  pkgs,
  self ? {},
  ...
}: let
  inherit (pkgs) lib;
  targetNamespace = "flux-pilot";
  inherit (import ../../../kubernetes/flux-images.nix {inherit pkgs;}) archives;
in {
  imports = [
    (import ../../../kubernetes {inherit pkgs;}).bootstrapModule
    ../../../modules/flux-git
  ];

  services.k3s.images = archives;

  # Keep isolation outside the inventory that the scoped reconciler can prune.
  services.k3s.manifests.flux-pilot.content = [
    {
      apiVersion = "v1";
      kind = "Namespace";
      metadata = {
        name = targetNamespace;
        labels."pod-security.kubernetes.io/enforce" = "restricted";
      };
    }
    {
      apiVersion = "networking.k8s.io/v1";
      kind = "NetworkPolicy";
      metadata = {
        namespace = targetNamespace;
        name = "default-deny";
      };
      spec = {
        podSelector = {};
        policyTypes = ["Ingress" "Egress"];
      };
    }
  ];

  services.flux-git = {
    enable = lib.mkDefault true;
    targetNamespace = lib.mkDefault targetNamespace;
    revision = lib.mkOptionDefault (
      if self ? dirtyRev
      then null
      else self.rev or null
    );
    url = lib.mkDefault "https://forgejo.internal/mutantmell-net/dotfiles.git";
    path = lib.mkDefault "./kubernetes/clusters/erebonia";
    caFile = lib.mkDefault pkgs.mmell.lib.data.pki.root;
  };
}
