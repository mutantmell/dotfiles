# Homelab documentation

Code and the network registry represent current homelab state for devices managed
by this repository. Separate implemented configuration from future design and from
behavioral checks, application/data state or manually managed hardware that code
does not establish. Future designs, execution plans and current focus belong in
Forgejo issues and milestones. The [tracking workflow](work-tracking.md) defines
lifecycle, milestone and agent-maintenance rules and preserves the historical
import mapping. [Migration disposition](../llm-notes/README.md) accounts for every
old note. Existing proposal documents below remain design context; track their
remaining work in Forgejo and update operator guidance as changes ship.

## Operator guides

- [Deployment and installation](deployment.md), [router deployment](router-deployment.md), [OpenWrt prebuilt firmware deployment](openwrt-deployment.md)
- [OpenWrt fleet capture and staged management](openwrt-operations.md)
- [Monitoring and dashboards](observability.md)
- [Recurring external WAN audit](network/wan-audit.md)
- [Jellyfin LDAP reconstruction](jellyfin-ldap.md)
- [Media layout](media-library.md) and [detailed ingestion](media-ingestion.md)
- [Identity resilience](identity-resilience.md), [JWK break-glass SSH](step-ca-jwk-break-glass.md), [identity incident response](authelia-incident-response.md)
- [Dev machines](dev-machine.md), [managed clients/workstations](client-workstations.md), [hostnames](hostnames.md)
- [Host identity](host-identity.md), [secrets](secrets.md), [security model](security-model.md)
- [Arteria gateway](arteria-gateway.md), [Git Pages](git-pages.md)

## Architecture and explicit proposals

- [Workload trust/network boundaries](network/workload-isolation.md)
- [DNS](network/dns.md) and [IPv6](network/ipv6.md)
- [Dated BT8 observed-state evidence](network/bt8-observed-state.md) — fresh capture required before deployment
- [Planned guest pull updates](host-pull-updates.md) and [single-host generation delivery](design/fleet-delivery.md)
- [Current and target cluster ownership](design/cluster-ownership.md)
- [One-way cert-manager adoption on Erebonia](cert-manager-handoff.md)
- [Erebonia networking and KubeVirt handoff](virtualization-handoff.md)
- [Native Woodpecker admission and Kyverno retirement](operations/native-build-admission.md)
- [Erebonia CI handoff](ci-handoff.md)
- [Selected persistent workstation ownership/bootstrap contract](design/workstation-lifecycle.md)
- [Deferred decisions and revisit conditions](design/deferred-decisions.md)
- [Proposed Pi sensor gateway](design/iot-device.md)

## Existing documents with identified follow-ups

The [organization transfer record](forgejo-org-transfer.md) records
pre-transfer observations and remaining verification, not current ownership.
The [deployment alternatives](deployment-options-comparison.md) and
[security audit report](security-audit-report.md) are dated analysis, not proofs
that every suggested control has been deployed.
