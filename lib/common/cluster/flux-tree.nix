# Keep host overlays and shared Kustomize bases at their Git-relative paths.
{
  lib,
  host,
}:
lib.fileset.toSource {
  root = ../../..;
  fileset = lib.fileset.unions [
    # Colocated Nix builds the release but is never published to Flux.
    # kubernetes-ownership checks the unfiltered build files separately.
    (lib.fileset.fileFilter (file: !(file.hasExt "nix")) (../../../hosts + "/${host}/kubernetes"))
    ../../../kubernetes
  ];
}
