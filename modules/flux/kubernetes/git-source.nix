{
  url,
  revision,
  caCertificate,
}: let
  namespace = "flux-system";
  metadata = {
    name = "nixos";
    inherit namespace;
  };
in {
  apiVersion = "v1";
  kind = "List";
  items = [
    # Flux reads HTTPS trust from a Secret even for anonymous clones.
    {
      apiVersion = "v1";
      kind = "Secret";
      metadata = {
        inherit namespace;
        name = "nixos-git-ca";
      };
      stringData."ca.crt" = caCertificate;
    }
    {
      apiVersion = "source.toolkit.fluxcd.io/v1";
      kind = "GitRepository";
      inherit metadata;
      spec = {
        interval = "1m";
        inherit url;
        ref.commit = revision;
        secretRef.name = "nixos-git-ca";
      };
    }
  ];
}
