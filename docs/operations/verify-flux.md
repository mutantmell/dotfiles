# Verify an Erebonia Flux rollout over SSH

Run this from the reviewed checkout on an x86_64 Linux operator station
with Nix flakes and SSH access to Erebonia. Use the same inputs as the
deployed build. The app supplies OpenSSH and Python. The station needs
neither a local kubeconfig nor a connection to the Kubernetes API.

```bash
nix run .#verify-flux -- erebonia.internal
nix run .#verify-flux -- admin@erebonia.internal --timeout 900
```

Use an existing administrative account. The default is
`root@erebonia.internal`. Supplying a hostname alone selects root.
Other accounts need permission to run `sudo -n bash -se`. Configure host
key verification and authentication as for an ordinary SSH session.
The app disables agent forwarding. It runs read-only queries on Erebonia
with the host's `k3s kubectl`. Erebonia supplies `jq` to decode the latest
Helm release on the host. Only its revision, status, chart version, bootstrap
identity and Operator image fields leave the host from that Secret. The
verifier does not copy the kubeconfig or request a reconciliation.

The command retries every ten seconds for up to ten minutes by default.
It exits successfully once all the following checks pass.

- The k3s source manifest links to the expected Nix store path from the
  workstation's flake. The app evaluates this path without building the
  image archives or OCI bundle locally.
- The HelmChart and the latest deployed Helm revision both match the pinned
  chart version, archive hash and Operator image. The installer Job is
  complete, the HelmChart reports no failure and the Operator Deployment
  carries the expected chart label.
- The FluxInstance is Ready for its current generation and has applied
  the selected distribution. The Operator and selected controller rollouts
  are complete and the running managers have the expected image IDs.
- The authenticated OCI source has fetched the selected revision. The
  infrastructure root and all expected child Kustomizations in
  `flux-system` are Ready at that revision. The platform HelmReleases
  in `flux-platform` match the rendered inventory and are Ready.

A nonzero exit means verification failed. Check the reported discrepancy
before continuing. A mismatched manifest path can mean the wrong checkout
or a switch that has not reached the intended generation. A failed Helm
revision can coexist with a Ready FluxInstance. Follow the
[Operator recovery procedure](../design/cluster-ownership.md#recovering-a-failed-operator-chart-upgrade)
for that case. Run the [workload checks](erebonia-oci.md#switch-and-check)
separately when changing CI or workload images.
