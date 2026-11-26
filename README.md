# Firewall-governed Azure LocalBox for edge IoT and AI

**Author:** Quintin De Kok

Validate the deployment and operating controls for Azure Local before the OEM hardware arrives. The starting point is a governed Azure landing zone, not a subscription where the workload team can create public IPs, change DNS or bypass the platform firewall.

Upstream Jumpstart LocalBox makes nested Azure Local approachable, but its greenfield, single-resource-group sandbox does not exercise a separately owned spoke, private management or a restricted outbound route. A single-VM K3s demo can demonstrate an MQTT or inference application, but not the Azure Local Resource Bridge and AKS Arc provisioning or placement contracts. The [Azure Local baseline](https://learn.microsoft.com/en-us/azure/architecture/hybrid/azure-local-baseline) starts with physical infrastructure and network switches. This reference fills the gap between those starting points. It does not replace any of them.

## Architecture at a glance

![Governed landing zone, private edge spoke, compute-region IoT Hub, deferred site options and split-region Azure Local registration](docs/diagrams/governed-localbox-topology.png)

The platform owns Virtual WAN, Azure Firewall, private DNS and private-only Premium Bastion. The workload deploys its outer Hyper-V host into the existing `snet-localbox-host` subnet, without a public IP or a second Bastion. Azure VM placement and Azure Local registration use separate regions and resource groups. The dashed panel groups optional site services omitted from the recorded lab run. [Topology and numbered flows](docs/diagrams/governed-localbox-topology.md).

![Lab-verified edge persistence, inference, private ACR pull, health ingestion and twin sync paths with deferred local MQTT and Managed Prometheus shown in dashed grey](docs/diagrams/edge-iot-ai-dataflow.png)

Raw OT telemetry, prompts and inference payloads remain local in the reference design. Solid blue connectors show paths verified in the nested lab run (`LAB-02` to `LAB-06`, `LAB-08` health and canary checks, and `LAB-09`), while dashed grey marks deferred site components not deployed in the lab run. Allowlisted health and device twin metadata use separate private paths to Azure. [Data plane and numbered flows](docs/diagrams/edge-iot-ai-dataflow.md).

## Repository layout

| Path | Contents |
| --- | --- |
| [`infra/platform`](infra/platform/) | Virtual WAN secured hub, firewall policy, DNS Private Resolver, point-to-site VPN, Bastion, shared monitoring and Premium ACR. |
| [`infra/spoke`](infra/spoke/) | Two-subnet edge spoke, firewall route, NSGs, central DNS links and endpoint DNS leaves. |
| [`infra/localbox`](infra/localbox/) | Brownfield outer host, separate registration target, private vault and storage prerequisites, scoped Arc roles. |
| [`infra/edge-ai-iot`](infra/edge-ai-iot/) | AKS Arc, Foundry extensions and roles, private IoT Hub, scoped Azure Monitor ingestion. |
| [`scripts/`](scripts/) | Read-only spoke hand-off, HCI and SMB health checks, explicit MOC repair and offline validation. |
| [`docs/`](docs/) | Architecture, deployment runbook, sizing and fidelity, diagrams and the [edge IoT and AI article](docs/article/edge-iot-ai.md). |
| [`docs/evidence/governed-localbox-validation.md`](docs/evidence/governed-localbox-validation.md) | Recorded nested-lab results, deployed versions and untested criteria. |
| [`tests/`](tests/) | Compilation, ARM contracts, sanitisation, documentation and diagram checks, and offline script behaviour with mocked dependencies. |

## Deployment and validation

1. **Platform:** Deploy the shared workspace and AMPLS, vWAN and secured hub, central DNS, operator access and private registry. Check the resolver, firewall and management path before vending the edge network.
2. **Spoke:** Vend the edge network. Confirm the host and endpoint subnet policies, then export the spoke and private DNS zone hand-off outside the repository.
3. **LocalBox:** Deploy the outer VM against the vended host subnet. Stage and register three nested nodes in the separate registration group. Use the private, no-witness ARM sequence, then verify HCI and storage before AKS provisioning.
4. **Edge:** Deploy AKS Arc and extensions, attach the private IoT Hub path, stage source-filtered monitoring and validate the local application path. Provision optional site applications and Connected Registry separately.

Use the [deployment guide](docs/deployment-guide.md) for the commands, phase gates and ownership-safe teardown. The [architecture reference](docs/architecture.md) documents the interfaces between phases.

```bash
bash scripts/validate.sh
```

Run with the Bicep version in [`.bicep-version`](.bicep-version), Bash, Python 3 and the pinned Azure Verified Modules already in the local Bicep cache. Set `BICEP_BIN` to select a different installed executable. Use `bicep restore` on a connected build machine to prime that cache before an offline run. Install `pwsh` to run the mocked PowerShell checks for SMB inspection and MOC repair. Without it those checks are skipped explicitly. The validation command does not restore modules, use Azure credentials or deploy resources.

The [recorded lab validation run](docs/evidence/governed-localbox-validation.md) was separate from those offline checks: **8 Pass / 0 Failed / 2 Not run** across `LAB-01`–`LAB-10`. `LAB-01` verified allowed and denied web egress from a nested guest. The separate private firewall-log query returned HTTP `403`, so the logs were not verified. `LAB-05` verified a synthetic cold-store prompt over internal HTTPS after a connected cold-cache fill using a direct private ACR mirror, not Connected Registry. `LAB-10` verified workload teardown, explicit disk cleanup and continued access to shared services.

## Known limitations

- **Manual nested bootstrap:** The default wrapper deploys the outer host only. An operator must stage approved ISO and bootstrap artefacts, provision the nested nodes and register Azure Local and Arc. The optional extension is a hook for an independently reviewed host-local command, not a bundled installer.
- **Private lab bootstrap:** The [three-node ARM sequence](docs/deployment-guide.md#phase-3-split-region-localbox-host-and-nested-infrastructure) was demonstrated with the deployment vault private and no cloud witness. It is not the standard portal flow or a production support claim.
- **CPU-only nested inference:** The documented ONNX profile is for placement, authentication, model caching and functional checks. A physical GPU configuration requires supported hardware, drivers and separately validated assignment or passthrough. No nested GPU performance is claimed.
- **No RDMA or physical switching simulation:** The lab does not qualify RDMA, the top-of-rack (ToR) switch pair, storage fabric behaviour, rack failover or OEM supportability.
- **Not a full edge application deployment:** The [lab record](docs/evidence/governed-localbox-validation.md) marks Azure IoT Operations and warmed-cache isolation (`LAB-07`) and Managed Prometheus via the Azure Monitor workspace (`LAB-08`) as `Not run`. The connected cold-cache inference check passed using a direct private ACR mirror. Connected Registry was not deployed. Private access restricts the route, not the data included in an authorised request.
- **Offline validation is not operational evidence:** Compile-time assertions and simulated script checks do not establish endpoint reachability, Arc reconciliation or a site readiness result. Use the [pre-hardware fidelity matrix](docs/fidelity-and-sizing.md#pre-hardware-fidelity-matrix) to decide which gates to run.

[Licence](LICENSE) · [Upstream attribution](NOTICE.md)
