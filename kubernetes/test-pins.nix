{
  pkgs,
  registry,
}: let
  inherit (pkgs) lib;
  # Change just the source digest while deliberately keeping the old archive hash.
  archiveChanges = pin: let
    changed = import ./archive-pin.nix (pin // {imageDigest = "sha256:${builtins.hashString "sha256" pin.imageDigest}";});
  in
    (pkgs.dockerTools.pullImage pin).outPath != (pkgs.dockerTools.pullImage changed).outPath;

  # Test the actual host helper with a synthetic version bump and a repack.
  active = charts:
    import ../hosts/erebonia/k3s/active-charts.nix {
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
  assert lib.all archiveChanges (builtins.attrValues registry.woodpecker);
  assert lib.all chartChanges (builtins.attrNames current.autoDeployCharts); true
