# Read the pinned scalar fields from the native resources at evaluation time,
# before Nix can build the offline chart and image fetchers.
{lib}: let
  workloads = ../../hosts/erebonia/kubernetes/workloads;
  fields = text: key:
    lib.concatMap (line: let
      match = builtins.match "[ ]+${key}: ([^ ]+)" line;
    in
      lib.optional (match != null) (builtins.head match))
    (lib.splitString "\n" text);
  single = values: assert builtins.length values == 1; builtins.head values;
  chart = name: single (fields (builtins.readFile (workloads + "/${name}-chart/chart.yaml")) "version");
  release = builtins.readFile (workloads + "/kyverno/release.yaml");
  image = component: let
    block = lib.splitString "\n      ${component}:\n" release;
    body = builtins.head (builtins.split "\n[ ]{0,6}[^ ]" (lib.last block));
    parts = lib.splitString "@" (single (fields body "tag"));
  in
    assert builtins.length block == 2 && builtins.length parts == 2; {
      finalImageTag = builtins.head parts;
      imageDigest = lib.last parts;
    };
in {
  kyverno = {
    version = chart "kyverno";
    controller = image "container";
    init = image "initContainer";
  };
  multus = chart "multus";
}
