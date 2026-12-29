# Keep host overlays and shared Kustomize bases at their Git-relative paths.
{
  lib,
  host,
}:
lib.fileset.toSource {
  root = ../../..;
  fileset = lib.fileset.unions [
    (../../../hosts + "/${host}/kubernetes")
    ../../../kubernetes
  ];
}
