# A fixed-output path depends on its name and output hash. Include the source
# identity so changing only the upstream digest can't reuse the old archive.
pin: let
  key = builtins.hashString "sha256" (builtins.toJSON (removeAttrs pin ["hash" "name"]));
in
  pin // {name = "docker-image-${key}.tar";}
