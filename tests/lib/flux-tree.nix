# Keep host overlays and shared Kustomize bases at their Git-relative paths.
{lib}:
lib.fileset.toSource {
  root = ../..;
  fileset = lib.fileset.unions [
    ../../hosts/erebonia/kubernetes
    ../../kubernetes
  ];
}
