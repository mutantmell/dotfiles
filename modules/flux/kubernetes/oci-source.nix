{
  url,
  certSecretName,
}: {
  apiVersion = "source.toolkit.fluxcd.io/v1";
  kind = "OCIRepository";
  metadata = {
    name = "nixos";
    namespace = "flux-system";
  };
  spec = {
    interval = "1m";
    inherit url;
    certSecretRef.name = certSecretName;
  };
}
