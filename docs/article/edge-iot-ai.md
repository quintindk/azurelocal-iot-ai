# Edge IoT and AI Without the Hardware Hangover: A Reference Architecture (and the LocalBox Harness to Test It)

When the racks are stuck in procurement purgatory, it's tempting to draw one more architecture diagram and hope the enterprise firewall is feeling generous on go-live day.

The good news is we don't have to wait for the tin. While the site team works through hardware lead times, the platform and network teams can start testing how the workload behaves with enterprise firewall rules, private DNS, and identity policies. A public IP on a dev VM makes for a quick demo. It tells you less about what happens when corporate security enters the chat.

This is a reference architecture for local IoT processing and AI inference. To test the bits we can before the hardware arrives, we paired it with a governed Azure Arc Jumpstart LocalBox test harness: an Azure Local lab nested inside an Azure VM in a platform-owned spoke. It gives teams a shared proving ground to work through three tricky questions up front: where the control plane registers, how much RAM a model actually demands before it'll get out of bed, and how to keep sensitive site data from accidentally wandering off to Azure.

**Scope:** This is an example architecture built in a nested Azure Local lab. It shows how to configure and check controls such as private connectivity, access to the model, and which data is sent to Azure. It does not establish that a deployment meets regulatory, privacy, security, or industry-specific requirements. Assess those requirements for your own deployment.

![Governed network topology with a private edge spoke and separate Azure Local registration region](https://raw.githubusercontent.com/quintindk/azurelocal-iot-ai/main/docs/diagrams/governed-localbox-topology.png)

_Figure 1. The host and its disks stay put in the compute region. The dashed line at 4 is the registration path. [Numbered topology walkthrough](https://github.com/quintindk/azurelocal-iot-ai/blob/main/docs/diagrams/governed-localbox-topology.md)._

## One edge, two regions (because cloud availability likes to keep us humble)

In an ideal world, your compute and your Azure Local registration live in the same region. Cloud regional availability can make that awkward. The host VM was happy to spin up in South Africa North, but the [Azure Local release used in the lab][azure-local-requirements] doesn't list South Africa North as a supported registration region.

So we split them. The lab host, its disks, the firewall, and the health Log Analytics workspace stayed in South Africa North. We used West Europe for Azure Local registration and the Container Insights workspace. That lets us exercise the spoke, routing, and DNS design without moving the workload. This is the lab's region pair. Before using the same split, check the supported registration regions and the requirements for each service in your planned deployment.

Callout 4 in the diagram untangles two things that often get lumped together. The [Azure Arc resource bridge][arc-resource-bridge] appliance runs as a VM on the nested cluster, while its Azure registration is in West Europe. The application is designed to process synthetic readings, prompts, and model responses inside the workload environment. The design sends selected health and device twin fields to Azure when connected. Registration, ongoing management traffic, and image synchronisation are separate flows. For a production deployment, review which data each configured service sends, where it goes, and what it retains.

The [governed LocalBox Bicep template](https://github.com/quintindk/azurelocal-iot-ai/blob/main/infra/localbox/main.governed-localbox.bicep) makes this split explicit: `computeLocation` places the outer VM, while `azureLocalInstanceLocation` and `azureLocalResourceGroup` point to the registration target. Before kicking off a deployment, check your pairing against the [supported regions and requirements][azure-local-requirements] for the release. It saves everyone an afternoon of deciphering cryptic ARM errors. From there, we still walk through bootstrapping the nested nodes, finishing registration, and handing a working custom location and logical network over to Azure Kubernetes Service (AKS) enabled by Azure Arc. Validating the inputs offline first makes running registration with real identities and policies much smoother.

## Picking the right proving ground

Picture a cold-store operator chasing a temperature alert. Nobody wants their freezer temperatures going to the public cloud just to find out a door is open. For this scenario, central support needs to know whether the service is running and which version it's on. A laptop is enough to try the logic. Testing it inside a corporate network is a different sport.

| Test setup | Use it to test | What to keep in mind |
| --- | --- | --- |
| **[Azure Arc Jumpstart LocalBox][jumpstart-localbox]** | Explore nested Azure Local in a standalone lab. | This setup doesn't exercise the routing, DNS, or access policies of a platform-owned spoke. |
| **Single-VM K3s demo** | Try an MQTT message flow or a local inference call. | This setup doesn't exercise the Azure Arc resource bridge, AKS provisioning, or placement on the target worker pool. |
| **Governed nested LocalBox (this harness)** | Exercise private connectivity, identities, and workload placement together before hardware arrives. | This setup doesn't test production load, GPU throughput, or what happens when someone trips over a power cord. |
| **[Physical Azure Local deployment][azure-local-baseline]** | Validate the actual hardware, storage, switches, and site network. | Not an option while the racks are still in procurement. |

It also helps to keep an eye on the bill together. If we're just checking whether an LLM can interpret a thermometer reading, spinning up a secured vWAN hub and a nested cluster is probably overkill. On the other hand, if the goal is proving a telemetry collector can reach a private endpoint through the firewall, those shared services _are_ the test. Check what the platform team already runs. Firewall, Bastion, retained disks, and private endpoints happily tick along on the meter whether a model is serving requests or sitting idle. The [fidelity and sizing guide](https://github.com/quintindk/azurelocal-iot-ai/blob/main/docs/fidelity-and-sizing.md#billing-continues-when-workloads-are-idle) separates those platform meters from workload costs like IoT Operations node hours so there are no surprises when Finance checks in.

## Who owns the pipes when you pull the plug?

In a clean [Azure landing zone design][azure-landing-zones], platform teams and workload teams have clear boundaries. Here, the platform team owns the secured Virtual WAN hub, Azure Firewall, and central DNS zones. The workload team receives a subnet resource ID. The host template deploys the VM, NIC, disks, and an optional bootstrap extension into an existing subnet. It doesn't provision the shared routes, DNS, or Bastion. Operators connect via point-to-site VPN and a [private-only Premium Bastion][private-bastion] sitting in a dedicated management spoke.

Before deploying a model, it helps for the network and workload teams to walk through three quick reality checks together:

- **Where are the packets actually going?** Both edge subnets have default outbound access disabled, with `0.0.0.0/0` pointing at the firewall while more-specific routes can steer private endpoint traffic. For the full check, read the host NIC's effective routes, try one allowed web endpoint and one blocked endpoint from a nested client, and check what the hub inspects under its [Virtual WAN routing policy][virtual-wan-routing].
- **What is the pod resolving?** Using the real service hostname keeps TLS happy, and the [DNS Private Resolver][dns-private-resolver] and central zones should hand back the private IP. Running the lookup and an authenticated call directly from inside the pod saves a lot of guesswork. If it works from a laptop and stalls inside the cluster, nested DNS is usually the first place to look rather than the target service's firewall.
- **What is our real egress policy?** Auditing the web allowlist against the [Azure Local firewall requirements][azure-local-firewall], plus the specific container images and Helm charts we're pulling, catches gaps early. One classic trap to watch for together: the reference allows outbound NTP on UDP/123 to public IPv4 addresses, which a web allowlist won't cover, so locking down approved internal time servers before go-live is worth adding to the list.

Teardown is a practical ownership test. In this lab, we recorded the shared subnets, routes and DNS links before removing the workload. A retained VPN client still reached shared services afterwards. We audited the detached disks before deleting them, then checked that none remained. Run those checks separately: removing the VM tells you neither what is still reachable nor which disks are still billed.

## Sizing for the first model request (and the Kubernetes math that sneaks up on you)

We chose a compact CPU model for functional testing. The architecture uses separate worker pools for standard apps and AI inference. It can be tempting to squeeze this onto the control plane, but a `Standard_A4_v2` node has 8 GiB of RAM, well shy of the [Foundry Local CPU inference requirement][foundry-requirements] of 14 GiB allocatable per node. The inference pool uses an 8 vCPU `Standard_D8s_v3` worker with 32 GiB of VM memory, not 32 GiB available to pods. The CPU lab can tell us whether the workload runs, not how many concurrent requests the site's GPUs can serve.

### How a 32 GiB node still chokes on a cache job

`StoreModel` is worth watching closely, as it has to haul the model weights into the local registry before the serving pod can do anything useful. The [documented cache job defaults][foundry-arc-extension] are a 16 GiB memory request and a 32 GiB limit. Kubernetes doesn't care what's printed on the VM spec sheet. Say the node has 27 GiB allocatable and existing pods have already requested 12 GiB. That leaves 15 GiB, so a 16 GiB cache job sits in `Pending` while the node looks like it has memory to spare.

On the inference pool, pairing a taint with a matching toleration and node selector for the model pods keeps noisy app pods off the hardware. It's worth double-checking where the cache job lands, too. For the compact CPU ONNX model in this lab, we set a 4 GiB cache request and an 8 GiB limit. That's a lab setting, not a sizing recommendation. Getting past the scheduler won't stop the kernel from killing a pod that runs out of memory unpacking weights. Swap the model, revisit the [cache and storage requirements][foundry-model-caching], and run another cold-cache test before trusting those numbers.

## Getting past the gatekeeper

A running model with no ingress or auth is just an expensive space heater. Before bringing in cert-manager and the Foundry Local extension, we like to verify that Istio accepted its `GatewayClass` and a test `Gateway` reports `Programmed`. The [Foundry Local prerequisites in the deployment guide](https://github.com/quintindk/azurelocal-iot-ai/blob/main/docs/deployment-guide.md#foundry-extension-prerequisites-and-caller-authorisation) capture the pinned Gateway API CRDs, Istio install order, and firewall checks for charts and images.

It also pays to keep identities cleanly separated. [Workload identity for AKS enabled by Azure Arc][aks-arc-workload-identity] lets a pod authenticate to Azure resources as itself.

**Preview note:** Workload identity is a self-service, opt-in preview for the release used in this lab. It's provided as is and as available, outside the service-level agreements and limited warranty, with best-effort support. Preview availability can vary by region, and features may change before general availability. Check the [current requirements and limitations][aks-arc-workload-identity] before deploying.

Access to the local inference endpoint is a separate decision. Enable [service account token support][foundry-service-account-tokens] on the Foundry Local extension, then name the allowed service accounts in each model deployment. Test both the cold-store app's account, which should pass, and a second account, which should be turned away. A cluster admin getting a `200 OK` from `curl` is reassuring, but it doesn't quite prove the lock works.

## Following one sensor reading through the site

![Animated edge data flow showing local acquisition, inference and commands, with separate health and device twin updates to Azure](https://raw.githubusercontent.com/quintindk/azurelocal-iot-ai/main/docs/diagrams/edge-iot-ai-dataflow.gif)

_Figure 2. The reading goes to the model and back via the local command path (1–4). Allowlisted health and twin updates take separate paths to Azure (6–7). [Numbered data flow walkthrough](https://github.com/quintindk/azurelocal-iot-ai/blob/main/docs/diagrams/edge-iot-ai-dataflow.md)._

Let's trace the intended path for that temperature alert. The validation plan swaps the freezer for a simulator. The simulator would publish a synthetic reading to the local MQTT broker in [Azure IoT Operations][azure-iot-operations]. The app would write the reading to disk, ask the local model what's going on, and send a test command back through the broker. The test would look for the simulator's acknowledgement. We didn't deploy Azure IoT Operations or run that loop in this lab. Azure IoT Hub is a separate path for selected device twin fields such as software version. It isn't part of the local command loop in this design.

Storage splits cleanly into two jobs:

- **App and evidence files** live on an [encrypted SMB share][smb-security]. From inside a pod, we can verify the volume bound via `smb.csi.akshci.com` and negotiated SMB 3.1.1 with encryption (`vers=3.1.1` and `seal`). Writing a synthetic reading, restarting the pod, and reading the file back is a quick way to prove persistence.
- **The local model registry used by Foundry Local** gets its own block-backed `ReadWriteOnce` volume so the model pod's retriever can pull cached artefacts locally.

The validation plan calls for two distinct states. We didn't run either end to end:

1. **Cold cache, healthy WAN:** Pull approved container images through the [connected registry feature of Azure Container Registry][connected-registry], cache the model in the local registry used by Foundry Local, and serve a request. To run the whole flow, add Azure IoT Operations, the registries, the model, and a test publisher. Our lab pulled from a private Azure Container Registry mirror instead of Connected Registry and sent a synthetic cold-store prompt directly to the model endpoint.
2. **Warmed cache, cut the cord:** With the model and images already cached, interrupt the cloud application routes for a set window. Keep the local broker, storage, and operator recovery path alive. Send a fresh synthetic reading and check for the simulator's acknowledgement. This is a controlled interruption, not an air-gapped deployment test. When the routes come back, watch what lands in central support. A stale "everything's fine" message arriving after a newer fault can mask an outage. Agree up front on what the publisher buffers, overwrites, or drops, and log the image and model versions so the site team can repeat the test.

## Shipping Azure only the signals it actually needs

For private Prometheus ingestion, the key detail is linking the Azure Monitor workspace's default Data Collection Endpoint (DCE) to your Azure Monitor Private Link Scope (AMPLS). The workspace holds the data, while the collector talks to the endpoint. Linking the workspace object by mistake is a quick way to send metrics vanishing into the void. Grabbing the default DCE and Data Collection Rule (DCR) from the workspace, binding the DCE to AMPLS, and granting the publisher rights to the DCR wires it up cleanly. Queries use a different private endpoint. The [Azure Monitor Private Link guidance for Kubernetes][monitor-private-link] describes both paths.

For app health records, it's worth sitting down with the support team to agree on every field. Component, availability, version, and memory pressure tell an engineer if a rollout broke or a node is just sweating. In this design, the publisher excludes raw payloads from the health record, and a `Direct` DCR projects only the approved columns. The publisher uses a federated identity rather than workspace keys. The health DCE and target Log Analytics workspace are both in AMPLS for the private [Logs Ingestion API][logs-ingestion-api] path.

It's also worth keeping an eye out for noisy neighbours. An app can be a model citizen while the Azure Monitor Agent quietly scrapes its `stdout` and ships sensitive details to the cloud anyway. Staging the [agent ConfigMap][monitor-agent-configmap] before turning on the extension lets us disable `stdout`, `stderr`, and environment variable collection, while keeping container logs and Kubernetes events out of the DCR. Running a paired test is a neat way to verify this: send one tagged health record that should land in Azure, and one harmless canary log entry that should stay local, then query for both in the same window. Testing both avoids the trap where an empty query just means the collector isn't running.

The other cloud path is the [device twin][iot-hub-device-twins], reporting software versions and pulling desired config over the [IoT Hub private endpoint][iot-hub-private-endpoint]. Set a name, type and range for every field. Leave a free-text diagnostics string open and, sooner or later, raw sensor data has a funny way of finding its way in there. Private Link controls the pipe, while the publisher controls what goes down it.

If your devices use certificate-based authentication, one option is to give each publisher its own X.509 certificate and keep the root CA's private key offline. Practise rotating one device certificate before touching the fleet. One wrinkle: [Azure IoT Hub doesn't check certificate revocation lists in this authentication flow][iot-hub-x509]. Test how a disabled device identity is rejected, and agree with your identity team on what to do if an issuing CA is compromised.

## What we test in the lab vs. what waits for the tin

**Recorded lab results (23–26 November 2026 UTC):** The [validation record](https://github.com/quintindk/azurelocal-iot-ai/blob/main/docs/evidence/governed-localbox-validation.md) documents **8 Pass / 0 Failed / 2 Not run**. Offline `bash scripts/validate.sh` checks compilation and contracts separately. It doesn't exercise the live lab.

- **Pass:** `LAB-01` effective routes, both subnet settings, nested guest allow and deny probes, and outbound NTP policy (the separate private firewall-log query returned HTTP `403`), `LAB-02` private workload paths, `LAB-03` gateway and model placement, `LAB-04` encrypted SMB persistence, `LAB-05` connected cold-cache inference with a synthetic cold-store prompt over internal HTTPS, `LAB-06` inference caller authorisation, `LAB-09` private Azure IoT Hub and device certificate checks, and `LAB-10` workload teardown with shared network and service access preserved. `LAB-05` used a direct private Azure Container Registry mirror, not Connected Registry.
- **Not run:** `LAB-07` didn't run Azure IoT Operations or warmed-cache isolation. `LAB-08` didn't deploy Managed Prometheus through the Azure Monitor workspace, though `Direct` DCR health ingestion and Container Insights canary filtering passed.

| Domain                        | Nested-lab checklist (not a list of passes)                                                                           | Validate it on the physical site                                                                                      |
| ----------------------------- | ---------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| **Network and management**    | Effective routes, private DNS from the actual pod, allow/deny firewall checks, shared network surviving host teardown. | Branch DNS forwarding, pulling a WAN circuit, operator access over the site's real network.                           |
| **Workload and inference**    | One synthetic reading, cold model start, allowed vs. denied caller auth, and simulator acknowledgement during isolation. | Real sensor timing, safety interlocks, GPU assignment, and throughput and latency at production concurrency.        |
| **Recovery and availability** | Reading a test record back after replacing a pod, using a dedicated AD service account and encrypted SMB mount.        | Storage rebuilds under load, top-of-rack switch failover, RDMA behaviour, and surviving actual physical fault domains. |

**Supportability:** This is an example built in a nested Azure Local lab, not a statement that Microsoft supports the combined configuration in production. Support, release compatibility, and feature availability depend on each product and how it's deployed. Before using the design on a physical site, check the documented requirements for the versions, hardware, and regions you plan to use.

When it's time for handover, go a step beyond "private ingestion passed" in a spreadsheet. Record which client and identity ran each test, which collector sent the data, and which table caught it.

Before the racks roll off the truck, get the network, security, and site leads together. Agree which lab results they'll accept, which tests need to be repeated on bare metal, and who owns each one. Future-you will thank present-you for not leaving that conversation until go-live week.

## References

### Project guides and diagrams

- [Reference implementation and repository overview](https://github.com/quintindk/azurelocal-iot-ai/blob/main/README.md)
- [Architecture reference](https://github.com/quintindk/azurelocal-iot-ai/blob/main/docs/architecture.md)
- [Deployment and validation guide](https://github.com/quintindk/azurelocal-iot-ai/blob/main/docs/deployment-guide.md)
- [Recorded lab validation evidence](https://github.com/quintindk/azurelocal-iot-ai/blob/main/docs/evidence/governed-localbox-validation.md)
- [Pre-hardware fidelity and sizing](https://github.com/quintindk/azurelocal-iot-ai/blob/main/docs/fidelity-and-sizing.md)
- [Governed LocalBox topology walkthrough](https://github.com/quintindk/azurelocal-iot-ai/blob/main/docs/diagrams/governed-localbox-topology.md)
- [Edge IoT and AI data flow walkthrough](https://github.com/quintindk/azurelocal-iot-ai/blob/main/docs/diagrams/edge-iot-ai-dataflow.md)

### Azure Local and networking

- [Azure Arc Jumpstart LocalBox][jumpstart-localbox]
- [Azure Local system requirements and supported regions][azure-local-requirements]
- [Azure Arc resource bridge overview][arc-resource-bridge]
- [Azure Local baseline architecture][azure-local-baseline]
- [Azure landing zones][azure-landing-zones]
- [Private-only Azure Bastion deployment][private-bastion]
- [Virtual WAN hub routing policies][virtual-wan-routing]
- [Azure DNS Private Resolver][dns-private-resolver]
- [Azure Local firewall requirements][azure-local-firewall]

### AKS enabled by Azure Arc, Foundry Local and workload dependencies

- [Foundry Local requirements on Azure Local][foundry-requirements]
- [Foundry Local Arc extension deployment and cache settings][foundry-arc-extension]
- [Foundry Local model caching and the StoreModel lifecycle][foundry-model-caching]
- [Workload identity for AKS enabled by Azure Arc (preview)][aks-arc-workload-identity]
- [Foundry Local service account token authentication][foundry-service-account-tokens]
- [Azure IoT Operations overview][azure-iot-operations]
- [SMB security and encryption][smb-security]
- [Connected registry in Azure Container Registry][connected-registry]

### Private monitoring and device management

- [Azure Monitor Private Link for Kubernetes][monitor-private-link]
- [Azure Monitor Logs Ingestion API][logs-ingestion-api]
- [Azure Monitor Agent ConfigMap for container log collection][monitor-agent-configmap]
- [Azure IoT Hub device twins][iot-hub-device-twins]
- [Azure IoT Hub private endpoints][iot-hub-private-endpoint]
- [Azure IoT Hub X.509 certificate authentication][iot-hub-x509]

[jumpstart-localbox]: https://github.com/microsoft/azure_arc/tree/main/azure_jumpstart_localbox
[azure-local-requirements]: https://learn.microsoft.com/en-us/azure/azure-local/concepts/system-requirements-23h2?view=azloc-2610&tabs=azure-public#azure-requirements
[arc-resource-bridge]: https://learn.microsoft.com/en-us/azure/azure-arc/resource-bridge/overview
[azure-local-baseline]: https://learn.microsoft.com/en-us/azure/architecture/hybrid/azure-local-baseline
[azure-landing-zones]: https://learn.microsoft.com/en-us/azure/cloud-adoption-framework/ready/landing-zone/
[private-bastion]: https://learn.microsoft.com/en-us/azure/bastion/private-only-deployment
[virtual-wan-routing]: https://learn.microsoft.com/en-us/azure/virtual-wan/how-to-routing-policies
[dns-private-resolver]: https://learn.microsoft.com/en-us/azure/dns/dns-private-resolver-overview
[azure-local-firewall]: https://learn.microsoft.com/en-us/azure/azure-local/concepts/firewall-requirements
[foundry-requirements]: https://learn.microsoft.com/en-us/azure/azure-sovereign-clouds/private/foundry-local/concept-requirements
[foundry-arc-extension]: https://learn.microsoft.com/en-us/azure/azure-sovereign-clouds/private/foundry-local/deploy-foundry-local-arc-extension
[foundry-model-caching]: https://learn.microsoft.com/en-us/azure/azure-sovereign-clouds/private/foundry-local/concept-model-caching
[aks-arc-workload-identity]: https://learn.microsoft.com/en-us/azure/aks-hybrid-edge/local/hyperconverged/workload-identity
[foundry-service-account-tokens]: https://learn.microsoft.com/en-us/azure/azure-sovereign-clouds/private/foundry-local/how-to-configure-service-account-token-authentication
[azure-iot-operations]: https://learn.microsoft.com/en-us/azure/iot-operations/overview-iot-operations
[smb-security]: https://learn.microsoft.com/en-us/windows-server/storage/file-server/smb-security
[connected-registry]: https://learn.microsoft.com/en-us/azure/container-registry/intro-connected-registry
[monitor-private-link]: https://learn.microsoft.com/en-us/azure/azure-monitor/fundamentals/private-link-vm-kubernetes
[logs-ingestion-api]: https://learn.microsoft.com/en-us/azure/azure-monitor/logs/logs-ingestion-api-overview
[monitor-agent-configmap]: https://learn.microsoft.com/en-us/azure/azure-monitor/containers/kubernetes-data-collection-configmap
[iot-hub-device-twins]: https://learn.microsoft.com/en-us/azure/iot-hub/iot-hub-devguide-device-twins
[iot-hub-private-endpoint]: https://learn.microsoft.com/en-us/azure/iot-hub/virtual-network-support
[iot-hub-x509]: https://learn.microsoft.com/en-us/azure/iot-hub/authenticate-authorize-x509
