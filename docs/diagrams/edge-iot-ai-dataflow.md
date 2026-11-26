# Edge IoT operations and Foundry Local data plane on AKS Arc

:::image type="complex" source="./edge-iot-ai-dataflow.png"
lightbox="./edge-iot-ai-dataflow.png"
alt-text="Edge data flow showing local acquisition, durable state, inference and command handling, with only selected health metrics and device twin metadata projected to Azure.":::
The edge boundary is the nested Azure Local lab or the physical edge site it represents. Azure IoT Operations, application workloads and inference run on AKS enabled by Azure Arc. The tainted inference pool uses `Standard_D8s_v3` for CPU-based ONNX validation, not production GPU benchmarking. Raw OT telemetry, prompts and inference inputs and outputs remain inside the edge boundary.

1. **Local acquisition.** Industrial assets or simulators publish locally to the Azure IoT Operations MQTT broker. Dataflows route selected messages to ingestion and state processing on the `workload` node pool.
2. **Durable commit.** Ingestion commits application state to the local Arc-enabled SQL Managed Instance. Agent and workflow workloads can read that state without a cloud data-plane call. OpenSearch and Prometheus keep local observability data available at the edge.
3. **Local inference.** Foundry Local `StoreModel` caches model artefacts in the local OCI registry, which is backed by a local block `ReadWriteOnce` (RWO) PVC. The operator and registry run outside the tainted `inference` pool. The model pod's retriever init container pulls the cached artefacts from that registry before the ONNX runtime starts. The agent or workflow sends its prompt to the local model pod and receives the result inside the site. The encrypted SMB 3.1.1 share, mounted by application workloads through `smb.csi.akshci.com`, holds shared application and evidence files, not model artefacts.
4. **Local command and readback.** The workflow publishes commands through the local MQTT broker. Assets return acknowledgements or readback via the broker to the local workflow. There is no cloud dependency in this loop.
5. **Local image pull.** The model workload pulls an approved image from Connected Registry. Populate and test the registry before isolation. This flow shows the local pull, not upstream image synchronisation, which is shown in [the topology diagram](./governed-localbox-topology.md).
6. **Allowlisted health signals.** Selected Prometheus metrics use the Azure Monitor Workspace's default ingestion data collection endpoint (DCE) linked to Azure Monitor Private Link Scope (AMPLS). Approved health records use the scoped health DCE and land in Log Analytics. AMPLS provides private reachability to the ingestion paths. The workspaces store the data.
7. **Allowlisted device twin sync.** A separate private path carries only selected desired and reported device twin properties to and from Azure IoT Hub.

Neither path carries raw OT samples, prompt text or inference payloads. Apply an explicit field allowlist at the publishing workload or collector. Firewall and Private Link limit the network paths, not the fields inside an encrypted request. This diagram covers application payloads, not the separate management and image-synchronisation paths shown in the topology.
:::image-end:::
