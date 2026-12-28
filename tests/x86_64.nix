{pkgs, ...}: {
  virtualization-network-adoption = import ./modules/virtualization-adoption {
    inherit pkgs;
    networkOnly = true;
  };
  woodpecker-worker-adoption = import ./modules/virtualization-adoption {
    inherit pkgs;
    workerOnly = true;
  };
  virtualization-adoption = import ./modules/virtualization-adoption {inherit pkgs;};
  cert-manager-adoption = import ./modules/cert-manager-adoption {inherit pkgs;};
  cert-manager-in-place = import ./modules/cert-manager-adoption {
    inherit pkgs;
    inPlace = true;
  };
  cert-manager-fresh = import ./modules/cert-manager-adoption {
    inherit pkgs;
    fresh = true;
  };
  flux-generation = import ./modules/flux-generation.nix {inherit pkgs;};
  woodpecker-integration = import ./modules/woodpecker-integration.nix {
    inherit pkgs;
  };
}
