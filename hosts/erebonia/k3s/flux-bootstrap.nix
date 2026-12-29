# Host selection for the Operator, offline imports, renderer and checks.
{pkgs}:
import ../../../lib/common/cluster/flux-bootstrap.nix {
  inherit pkgs;
  host = "erebonia";
  # Skopeo OCI layouts for the offline bootstrap.
  preloadHashes = {
    flux-operator = "sha256-9nahXJwJaUA6UHja2ec1iG78GIAiVJlTlmmXdbsjO+U=";
    helm-controller = "sha256-auASSoa+4Kjed3w527DPRzk5zqPamZgJoCZ1We+Aq54=";
    kustomize-controller = "sha256-4vG09R+5p1ocS9dOkH3E8lNe+InneH7g6k0p4E0CWP0=";
    notification-controller = "sha256-jHQJ/gZkNdf9LxRgvblbXm4bEtHg0q+/WL1qRnjL75I=";
    source-controller = "sha256-JZDf4/ofVnugYFMxqyCUFwkFJVTZIEZTpijgPmGLXWU=";
  };
  controllerDigests = {
    source-controller = "sha256:bd319b86a104e1e9ead3b72031f6c34effb667d05392e5ac6dda2b3ada53637d";
    kustomize-controller = "sha256:1602681c9415de22d3dd9164b9e12713716e82856e1010c383b5f6dd3d5ccf4d";
    helm-controller = "sha256:c242ddc0cc273b3c9c40081e67245c5f3e943f24276792938a3185418f9d4ebd";
    notification-controller = "sha256:74d21c931e072ab5ec8880f4b83a1cc3d243e530b20633183deea125a1069098";
  };
}
