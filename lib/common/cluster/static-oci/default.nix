# Include at server scope in a dedicated HTTPS virtual host. All routes and
# their backing files are selected at build time, independent of runtime state.
{
  pkgs,
  repositories,
}:
pkgs.runCommand "static-oci.conf" {
  layouts = builtins.toJSON (builtins.mapAttrs (_: toString) repositories);
} ''
  ${pkgs.python3}/bin/python ${./render.py} "$layouts" > "$out"
''
