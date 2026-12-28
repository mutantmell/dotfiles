# Host selection for the Operator, offline imports, renderer and checks.
{pkgs}:
import ../../../lib/common/cluster/flux-bootstrap.nix {
  inherit pkgs;
  host = "erebonia";
  # Skopeo OCI layouts for the offline bootstrap.
  preloadHashes = {
    flux-operator = "sha256-9nahXJwJaUA6UHja2ec1iG78GIAiVJlTlmmXdbsjO+U=";
    helm-controller = "sha256-MQaTuAXG/BpqmCQz/ZfLrvuxzOdnj7H8f67WlNXXgX4=";
    kustomize-controller = "sha256-+xxMB4MYk13QBfMuJNtqupRffqKbM7/66kwR5oGpfC4=";
    notification-controller = "sha256-LSM0+u405vkqMyqTcrD/+PiB+5+QZHCxMFz3DRFjylI=";
    source-controller = "sha256-Yyn8jSnBuo/ScpJJdG3ILieOX9Nx+C1uGL06XM9WjG0=";
  };
  controllerDigests = {
    source-controller = "sha256:65172e2405cf95b92c4b00cefd28d5e8ffd1f81d6d097f85c6e83a9c557c9def";
    kustomize-controller = "sha256:70e2a25edeee82690e68662409fb1b60f7d3084c93435e8ab5337a6e0244ffed";
    helm-controller = "sha256:b4b8f7715cc7cb61382eeb82bea108d1bdd965b00e7192c5dc9ab7436a33658b";
    notification-controller = "sha256:75842ecfcca4397a788051d6b00ec34f96ea74788c92d9c360fc4d196ea04551";
  };
}
