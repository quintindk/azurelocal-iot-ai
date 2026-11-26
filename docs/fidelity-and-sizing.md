# Pre-hardware fidelity and sizing

A nested result is evidence for the configuration and conditions tested. It is not a substitute for OEM qualification or a performance statement. The offline suite checks ARM contracts, the spoke hand-off, SMB encryption checks and the MOC peer-repair ledger with mocked dependencies. It does not prove that a share or a repair works on the target cluster. The middle column sets the evidence to collect in the deployed lab.

## Pre-hardware Fidelity Matrix

| Area | What a nested validation can prove | What still requires physical hardware or a site rehearsal |
| --- | --- | --- |
| Landing zone and operator path | The outer NIC has no public IP. The private Bastion path works for an authorised operator. TCP web traffic reaches approved FQDNs and fails to an unapproved destination. Verify NTP is narrowed to approved time endpoints before go-live. DNS and Private Link are exercised from real consuming clients. | Site routing to the hub, DNS forwarding through the branch, latency and failure of each WAN circuit. |
| Split-region Azure Local and Arc | Registration and operator actions work in the selected service region while compute remains local to the evaluation host. Resource Bridge can reconcile an AKS cluster through its custom location. | Site identity, custom-location recovery, proxy constraints and outage handling on actual qualified hardware. |
| Storage and node operations | Cluster membership inspection, eligible peer-driven MOC repair, CSV and S2D state, and encrypted SMB 3.1.1 on a bound PV. A separate restart and readback can test application persistence. | Physical disk endurance and controller behaviour, rebuild and failover under pressure, multi-rack capacity, and the real S2D/RDMA network. |
| IoT flow and identity | A synthetic MQTT publish, durable state change, local command acknowledgement and a twin update over the private endpoint. Prove an excluded field does not leave the publisher and a disabled X.509 identity cannot reconnect. | Device enrolment at fleet scale, actual industrial timing and protocols, safe command behaviour, site continuity under prolonged isolation. |
| Foundry Local | A supported CPU ONNX model caches, starts, authenticates callers and returns a valid response on the intended tainted pool. | GPU assignment or passthrough, CUDA compatibility, NUMA and GPU memory pressure, throughput and latency at the site concurrency target. |
| Scoped Azure Monitor | Private DCE ingestion and scoped publisher identity work. Positive allowed samples arrive and labelled excluded event and log fixtures do not arrive. | Revalidate DNS and permissions from the actual site, and quantify volume, buffering and recovery after WAN outages. |
| Physical fabric and support | Nested virtual switching exposes some addressing and dependency errors. It does not simulate RDMA, physical ToR switches or a rack failure. | OEM support, switch pair failover, network intents, RDMA routing and congestion controls, power and fault-domain tests. Use the [Azure Local baseline](https://learn.microsoft.com/en-us/azure/architecture/hybrid/azure-local-baseline). |

## Sizing and scheduling arithmetic

| Candidate | Advertised capacity | Role in this design |
| --- | --- | --- |
| `Standard_A4_v2` | 4 vCPU, 8 GiB | Control plane only here. Even zero reservations cannot reach the 14 GiB Foundry Local CPU allocatable floor. |
| `Standard_D4s_v3` | 4 vCPU, 16 GiB | The [documented CPU minimum](https://learn.microsoft.com/en-us/azure/azure-sovereign-clouds/private/foundry-local/concept-requirements) when at least 14 GiB is allocatable. Not this reference's worker sizing. |
| `Standard_D8s_v3` | 8 vCPU, 32 GiB | Minimum **for the chosen reference profile**, not the product minimum. The separate `workload` and `inference` pools make controller and model placement predictable and provide more headroom for system pods, cache jobs and the model. |

Read `status.allocatable` on each worker, then compare it with requests already scheduled on that same worker. Do not use the outer Azure VM's available memory as an AKS scheduling signal. One node with **27 GiB allocatable** and **12 GiB already requested** has **15 GiB** left for another pod. At the documented `StoreModel` defaults of **16 GiB request / 32 GiB limit**, that job cannot schedule on this node. The scheduler compares **requests**, not the 32 GiB limit, to remaining capacity. If a cache job does schedule, a high limit still does not guarantee memory will be available under contention.

[`foundry-extensions.bicep`](../infra/edge-ai-iot/foundry-extensions.bicep) sets `cacheMemoryRequest = '4Gi'` and `cacheMemoryLimit = '8Gi'` for the compact CPU ONNX validation profile. With the example node above, a 4 GiB request leaves 11 GiB of request capacity, before considering other constraints. Test a cold cache fill and read back actual rendered requests, limits, selectors and tolerations. Watch for `FailedScheduling`, eviction, `OOMKilled` and disk pressure. Increase capacity or retune the reviewed cache sizing if the model cannot fill at 8 GiB. Never treat the override as a prescription for every model. See the official [extension settings](https://learn.microsoft.com/en-us/azure/azure-sovereign-clouds/private/foundry-local/deploy-foundry-local-arc-extension) and [caching lifecycle](https://learn.microsoft.com/en-us/azure/azure-sovereign-clouds/private/foundry-local/concept-model-caching).

The `inference` pool carries `sku=inference:NoSchedule`. An inference pod needs a matching toleration and `nodeSelector: {sku: inference}`. If a cache job is rendered onto that pool, it needs suitable placement as well. Check each rendered workload rather than assuming the operator copies model placement to the cache job. The template leaves model authoring and release-specific placement settings to the operator. Keep separate budgets for the cache job, model containers and sidecars, image and temporary storage and the registry PVC. The default `registryStorageSize = '100Gi'` configures the local block RWO PVC backing the OCI model registry in this design, not every model's extracted weight capacity. The encrypted SMB share is budgeted separately for application and evidence files.

Physical cutover starts with supported OEM hardware and GPU SKUs, a driver and device plug-in check, and an exposed accelerator resource visible to Kubernetes. Test a supported GPU model, measure throughput and tail latency, and repeat warm and cold starts under concurrency. `gpuRuntime`, `gpuExecutionProvider`, `gpuResourceName` and `gpuCount` describe the hand-off, not the hardware deployment.

## Outer host capacity for three nodes

The reference lab ran three 64 GiB, 8-vCPU Azure Local guests plus a 4 GiB, 2-vCPU AD guest on `Standard_E32s_v6`. That allocates 196 GiB and 26 vCPUs from the outer host's 256 GiB and 32 vCPUs. This is a bootstrap budget, not proof of capacity for AKS or model caching.

Three 128 GiB boot VHDs and twelve 170 GiB data VHDs total 2,424 GiB. Allowing 80 GiB for the AD guest brings the maximum VHD budget to 2,504 GiB, before saved state, filesystem overhead or free-space reserve. The default eight 256 GiB data disks cannot hold that. Eight 512 GiB disks provide 4 TiB raw, but even a theoretical two-copy mirror tops out at 2 TiB. A `Simple` pool can fit the demonstration only if its usable capacity and reserve pass inspection. It does not survive the loss of a pool member. Keep guest and host storage accounting separate. Do not overcommit thin VHDs or resize a retained disk as an incidental deployment effect.

## Billing continues when workloads are idle

| Meter | What to budget independently of inference requests |
| --- | --- |
| [Azure IoT Operations](https://azure.microsoft.com/en-us/pricing/details/iot-operations/) | Per-node hours for nodes running Azure IoT Operations components, subject to the plan. Do not multiply the inference pod count or assume every cluster node is billable. Check separate Azure Device Registry and related service meters. |
| [Azure Arc-enabled SQL](https://azure.microsoft.com/en-us/pricing/details/azure-arc/) | Confirm the actual SQL product, tier and licence. A billable Arc SQL plan can accrue capacity or licence usage while the application is idle. Azure Hybrid Benefit, existing licences and usage reporting affect the charge. |
| [Private endpoints](https://azure.microsoft.com/en-us/pricing/details/private-link/) | Billable endpoint hours and applicable data processing. Count the number of endpoints across platform and workload scopes. |
| [Azure Firewall](https://azure.microsoft.com/en-us/pricing/details/azure-firewall/) | Firewall deployment hours and data processing, plus applicable secured hub and networking charges. |
| [Azure Bastion](https://azure.microsoft.com/en-us/pricing/details/azure-bastion/) | Deployed SKU and scale unit charges, plus applicable transferred data. Absence of an RDP session does not remove the deployed Bastion meter. |

Also budget the outer VM, detached disks, VPN and vWAN services, registry, IoT Hub, diagnostics and monitoring ingestion. Verify current pricing for the region and agreement instead of copying a lab total. Stopping the outer VM does not remove the shared services, retained disks or licensed resources. The [deployment guide](deployment-guide.md#teardown-prove-the-ownership-boundary) separates workload disposal from platform retention.
