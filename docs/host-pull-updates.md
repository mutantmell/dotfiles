# Planned NixOS pull updates

Edith is the initial target for in-guest updates. It remains on Incus pending
migration. No physical host is enrolled by this decision.

After explicit enrollment, pinned Comin inside Edith will pull reviewed
`main` with read-only access, evaluate the guest configuration and use trusted
substitutes or build locally. A merge can activate a change before advisory CI
finishes. Pause updates before maintenance or recovery, including when a shared
module changes, and verify the running generation before resuming. Keep reboots
under operator control.

The [workstation lifecycle](design/workstation-lifecycle.md) covers identity
fencing, interrupted activation and independent recovery. Test these controls
before enabling them on the production workstation. Retain manual deployment,
SSH and a known-good boot generation.

For single-host Kubernetes, the operator selects the [platform and Flux
inputs](design/fleet-delivery.md) by activating a NixOS generation. Host
activation does not select Edith's guest OS revision. A future multi-host
cluster warrants a separate review of Git and CI promotion.
