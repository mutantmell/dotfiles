# Import in a dedicated HTTPS virtual host. The repository names are known
# at evaluation time. Only the tree builders need to know the final digests.
{
  pkgs,
  repositories,
}: let
  inherit (pkgs) lib;
  manifestType = "application/vnd.oci.image.manifest.v1+json";
  locationsFor = repository: layout:
    assert lib.assertMsg (builtins.match "[a-z0-9]+([._/-][a-z0-9]+)*" repository != null)
    "unsupported OCI repository: ${repository}";
    let
      # The only regex metacharacter permitted above is a literal dot.
      repo = lib.replaceStrings ["."] ["[.]"] repository;
      root = pkgs.runCommand "static-oci-repository" {inherit layout;} ''
        ${pkgs.python3}/bin/python ${./link.py} "$layout" "$out/v2/${repository}" ${manifestType}
      '';
      location = mediaType: {
        inherit root;
        extraConfig = ''
          default_type ${mediaType};
          add_header Docker-Content-Digest $digest;
        '';
      };
      pattern = kind: ''~ "^/v2/${repo}/${kind}/(?<digest>sha256:[0-9a-f]{64})$"'';
    in {
      ${pattern "manifests"} = location manifestType;
      ${pattern "blobs"} = location "application/octet-stream";
    };
in {
  extraConfig = ''
    if ($request_method !~ ^(GET|HEAD)$) { return 405; }
    max_ranges 1;
    gzip off;
  '';
  locations =
    {
      "= /v2/" = {
        extraConfig = "default_type application/json;";
        return = "200 '{}'";
      };
      "/".return = 404;
    }
    // lib.concatMapAttrs locationsFor repositories;
}
