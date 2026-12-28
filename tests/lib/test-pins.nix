{
  pkgs,
  registry,
  images,
  preload,
}: let
  inherit (pkgs) lib;
  inherit (pkgs.mmell.lib) oci;
  # Registry ports and nested repository paths must survive formatting.
  sample = {
    registry = "registry.example:5000";
    repository = "a/b/controller";
    digest = "sha256:${builtins.hashString "sha256" "example"}";
  };
  # Change just the source digest while deliberately keeping the old archive hash.
  preloadChanges = name: let
    pin = images.${name};
  in
    (preload name pin).outPath != (preload name (pin // {inherit (sample) digest;})).outPath;
  archiveChanges = pin: let
    changed = import ../../lib/common/cluster/local-images/archive-pin.nix (pin // {imageDigest = "sha256:${builtins.hashString "sha256" pin.imageDigest}";});
  in
    (pkgs.dockerTools.pullImage pin).outPath != (pkgs.dockerTools.pullImage changed).outPath;

  # Test the actual host helper with a synthetic version bump and a repack.
  active = charts:
    import ../../hosts/erebonia/k3s/active-charts.nix {
      inherit lib charts;
      packages = lib.mapAttrs (name: _: {package = name;}) charts;
    };
  inherit (registry) charts;
  current = active charts;
  chartChanges = name: let
    change = attrs: let
      result = active (charts // {${name} = charts.${name} // attrs;});
      url = result.autoDeployCharts.${name}.extraFieldDefinitions.spec.chart;
    in
      assert result.charts.${builtins.baseNameOf url} == name; url;
    version = change {version = "0.0.0";};
    hash = change {hash = lib.fakeHash;};
    existing = current.autoDeployCharts.${name}.extraFieldDefinitions.spec.chart or "";
  in
    version != existing && hash != existing && version != hash;
in
  assert oci.imageRef sample == "registry.example:5000/a/b/controller@${sample.digest}";
  assert oci.taggedImageRef sample "v1" == "registry.example:5000/a/b/controller:v1@${sample.digest}";
  assert builtins.attrNames registry.flux.preloadHashes == builtins.attrNames images;
  assert lib.all preloadChanges (builtins.attrNames images);
  assert lib.all archiveChanges (builtins.attrValues registry.woodpecker);
  assert !(current.autoDeployCharts ? flux2 || current.autoDeployCharts ? cert-manager || current.autoDeployCharts ? multus);
  assert lib.all chartChanges (builtins.attrNames current.autoDeployCharts); true
