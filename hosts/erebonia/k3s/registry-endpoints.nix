# containerd runs on the node. Flux runs in a pod, where localhost would
# point back to the pod. Use the k3s CNI gateway without depending on DNS.
rec {
  imagePort = 5000;
  images = "localhost:${toString imagePort}";
  gateway = "10.42.0.1";
  sourcePort = 5001;
  source = "oci://${gateway}:${toString sourcePort}/clusters/erebonia";
}
