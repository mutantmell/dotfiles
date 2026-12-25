# Preserve the static URLs of the four charts already deployed at 57fbf839.
# These are fingerprints of the original pin records, not pins to update.
# Subsequent revisions need a different URL for k3s to observe an upgrade.
{
  lib,
  charts,
  packages,
  # TODO(#354): Remove this argument and the flux2 fingerprint below.
  community ? true,
}: let
  original = {
    cert-manager = "df0444c6f87f37b1d827fd2df8540dcbcf3087d1bb5aaaf9c44fec42ed314658";
    flux2 = "b108c891d48a7d779731bb8b69729bac22267aa65499ea614e9bc9fe81a533ea";
    kyverno = "ca651b7f2135b43c90a4aaedfcb0c8be50943dfc7f3c58ff066a10cd415c35e7";
    multus = "1e0741fdfd1f461b0bd024d345384e8b0d46ec1a2e5fa9773822bce80c7360e7";
  };
  # TODO(#354): Drop the flux2 filter and map over original directly.
  active = lib.mapAttrs (name: _: charts.${name}) (
    if community
    then original
    else removeAttrs original ["flux2"]
  );
  revision = chart: builtins.hashString "sha256" (builtins.toJSON chart);
  changed = lib.filterAttrs (name: pin: revision pin != original.${name}) active;
  filename = name: pin: "${name}-${revision pin}.tgz";
in {
  autoDeployCharts =
    lib.mapAttrs (name: pin:
      pin
      // lib.optionalAttrs (builtins.hasAttr name changed) {
        extraFieldDefinitions.spec.chart = "https://%{KUBERNETES_API}%/static/charts/${filename name pin}";
      })
    active;
  # Use the exact NixOS-verified archive. No chart-specific Helm values required.
  charts = lib.mapAttrs' (name: pin: lib.nameValuePair (filename name pin) packages.${name}.package) changed;
}
