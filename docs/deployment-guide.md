# Phased deployment guide

Run from the repository root. Platform and workload owners apply only their own scopes. Treat the parameters and addresses in the example files as illustrative, not as live inventory.

## Before deployment

- Keep the Azure CLI configuration directory (`AZURE_CONFIG_DIR`, normally `$HOME/.azure`), parameter files, login state and evidence in protected directories **outside the checkout**. `bash scripts/validate.sh` scans ignored files too. If an existing login is rooted in the checkout, validate the same source revision in a clean checkout and move the deployment login outside the repository before the next run. Do not bypass the sanitisation check or commit credentials, registration material or live readbacks.
- Run `bash scripts/validate.sh`. On a connected machine, restore the Azure Verified Modules into the pinned Bicep cache before validating offline. For deployment, check `az bicep version` as well. The Azure CLI can use a different binary from the validator when `AZURE_CONFIG_DIR` is set. If the pinned binary is already installed as `bicep`, put its directory on `PATH` and set `AZURE_BICEP_USE_BINARY_FROM_PATH=true`. Otherwise install the pinned version with `az bicep install --version "v$(cat .bicep-version)"` in the external CLI config directory.
- Verify the authenticated tenant and subscriptions with `az account show`. Use the subscription IDs explicitly and confirm the providers and permissions for each phase. Phase 1 requires `Microsoft.Network`, `Microsoft.OperationalInsights`, `Microsoft.Insights` and `Microsoft.ContainerRegistry`. Check them with `az provider show --namespace <provider> --subscription "$PLATFORM_SUB" --query registrationState`. Register only the missing providers for the approved scope. Review [Azure Local deployment permissions](https://learn.microsoft.com/en-us/azure/azure-local/deploy/deployment-arc-register-server-permissions) separately before Arc registration.
- Agree the target groups, firewall destinations, private operator access and [costs](fidelity-and-sizing.md#billing-continues-when-workloads-are-idle). Check group names against existing resources. Compare hub, VNet, subnet, VPN client and nested ranges with Azure inventory, connected site prefixes and real operator routes, including other VPNs and container networks. Changing a prefix means reconciling every consumer, including the firewall source rules, resolver address and endpoint NSG. Do not use example names or addresses as inventory.
- Check platform service availability and quotas independently of the compute and registration regions. Before spending on a lab intended to reach Phase 4, confirm the Azure Local release, its supported registration region and [private bootstrap path](#phase-3-split-region-localbox-host-and-nested-infrastructure), then verify Resource Bridge, AKS Arc and Foundry Local compatibility. In the compute region, use `az vm list-skus`, `az vm list-usage` and `az vm image show` with `--subscription "$EDGE_SUB" --location "$LOCATION"` to confirm the chosen Esv6 SKU has no applicable restriction, both regional and family vCPU quotas have room, and the exact Windows image version exists. Available quota is not a capacity reservation.
- Set `PLATFORM_SUB`, `EDGE_SUB`, `PLATFORM_LOCATION`, `LOCATION` (compute), `ARC_LOCATION` (registration), `CONNECTIVITY_RG`, `DNS_RG`, `MONITOR_RG`, `NETWORK_RG`, `WORKLOAD_RG`, `ARC_RG`, `ENDPOINT_RG` (the group that owns the LocalBox private endpoints), `VNET`, and `PARAM_DIR` to approved values. Match overrides across templates. The commands below use ARM parameter JSON with `--template-file`. Use the Bicep examples as a parameter map. When copying a `.bicepparam` outside the checkout, rewrite `using` to resolve from the new file's directory. Do not save compiled secrets.

These Bash helpers select the deployment scope. Run the relevant `what-if` with the actual parameters, inspect warnings and make sure the expected resources are covered before approval. An ignored or unexpanded resource is not a verified no-op. Apply the same template and parameters in incremental mode only after approval. Re-run the preview if the inputs change.

```bash
sub_deploy() {
  local verb=$1 sub=$2 region=$3 name=$4 template=$5
  shift 5
  az deployment sub "$verb" --subscription "$sub" --location "$region" \
    --name "$name" --template-file "$template" --no-prompt true "$@"
}
rg_deploy() {
  local verb=$1 sub=$2 rg=$3 name=$4 template=$5
  shift 5
  az deployment group "$verb" --subscription "$sub" --resource-group "$rg" \
    --name "$name" --template-file "$template" --no-prompt true "$@"
}
```

Use provider validation for approval. `--validation-level Template` can check structure while a prerequisite is missing, but does not validate provider constraints or permissions. A successful preview does not reserve permissions. If time-limited access expires before apply, restore the approved access, check whether the deployment was submitted and rerun the preview. Do not change the validation level to work around an authorisation failure. A timed-out CLI process does not cancel an ARM deployment. Check the same deployment with `az deployment group show` or `az deployment sub show` before retrying. If it fails, inspect `az deployment operation group list` or `az deployment operation sub list` at the same scope. Follow the failed nested deployment to its provider error and check which resources already exist.

## Phase 1: Platform landing zone

### Bootstrap monitoring and Virtual WAN

Set `WORKSPACE_NAME`, `AMPLS_NAME` and `VWAN_NAME` to the approved names. Preview the [workspace and shared Private Link scope](../infra/platform/monitoring.bicep) at subscription scope:

```bash
monitor_params=("location=$PLATFORM_LOCATION" "resourceGroupName=$MONITOR_RG"
  "workspaceName=$WORKSPACE_NAME" "privateLinkScopeName=$AMPLS_NAME")
sub_deploy what-if "$PLATFORM_SUB" "$PLATFORM_LOCATION" platform-monitoring \
  infra/platform/monitoring.bicep --parameters "${monitor_params[@]}"
```

After approval, run the same command with `create`. Read the workspace ID and the AMPLS ID, not just their names:

```bash
az deployment sub show --subscription "$PLATFORM_SUB" --name platform-monitoring \
  --query 'properties.outputs.{workspaceResourceId:workspaceResourceId.value,privateLinkScopeResourceId:privateLinkScopeResourceId.value}'
```

Use `az group show --subscription "$PLATFORM_SUB" --name "$CONNECTIVITY_RG"` to confirm an existing approved connectivity group. If absent, create the approved group with `az group create --subscription "$PLATFORM_SUB" --location "$PLATFORM_LOCATION" --name "$CONNECTIVITY_RG"`. The group must exist before previewing [Virtual WAN](../infra/platform/vwan.bicep):

```bash
rg_deploy what-if "$PLATFORM_SUB" "$CONNECTIVITY_RG" platform-vwan \
  infra/platform/vwan.bicep --parameters location="$PLATFORM_LOCATION" vwanName="$VWAN_NAME"
```

After approval, run the same command with `create` and read back `properties.outputs.virtualWanResourceId.value` with `az deployment group show` in `CONNECTIVITY_RG`.

### Secure the hub

Populate `connectivity.json` using the [secured hub example](../infra/platform/connectivity.example.bicepparam). Pass `virtualWanResourceId` and `logAnalyticsWorkspaceResourceId` from the earlier deployments. Set `sourcePrefixes`, `dnsResolverAddresses` and `approvedWebFqdns` for the actual site and versions. The resolver IP must match the static IP planned for the DNS VNet. HTTP and HTTPS over TCP use explicit FQDN and port rules. The [baseline NTP rule](../infra/platform/network/standard-egress-policy.json) allows outbound `UDP/123` to public IPv4 destinations. Before go-live, narrow the NTP destination rule to organisation-approved time endpoints and test them. Review Entra, Arc, Kubernetes extensions, approved image sources and certificate validation separately.

```bash
rg_deploy what-if "$PLATFORM_SUB" "$CONNECTIVITY_RG" secured-hub \
  infra/platform/connectivity.bicep --parameters "@$PARAM_DIR/connectivity.json"
# After approval:
rg_deploy create "$PLATFORM_SUB" "$CONNECTIVITY_RG" secured-hub \
  infra/platform/connectivity.bicep --parameters "@$PARAM_DIR/connectivity.json"
```

Retain `virtualHubName` and `firewallPrivateIp` from the successful deployment. An empty firewall private IP is not a valid hand-off for the edge UDR. If only the output readback failed, inspect the deployment operations and verify the hub, firewall, policy, diagnostics and routing intent independently. Read `properties.hubIPAddresses.privateIPAddress` from the exact firewall resource with `az resource show --ids "$FIREWALL_ID" --subscription "$PLATFORM_SUB" --api-version 2025-05-01`, where `FIREWALL_ID` is the verified firewall's ARM ID. Retain the failed deployment evidence and confirm the actual configuration matches the reviewed plan before using the address. Do not replay the shared hub just to recover an output.

### Add private services and operator access

Apply DNS services first. The VPN can then be deployed before the private endpoints so the operator has a test path. Preview each deployment and obtain approval before applying it. Use `sub_deploy` or `rg_deploy` at the scope shown, with the corresponding ARM parameter file. Retain outputs from successful deployments in `PARAM_DIR` or an approved evidence store.

| Template | Scope | Inputs and hand-off |
| --- | --- | --- |
| [DNS services](../infra/platform/dns-services.bicep) | Platform subscription | Pass `hubSubscriptionId`, `hubResourceGroupName`, `hubName` and the approved DNS VNet and resolver addresses. Retain `resolverInboundIp` and `monitorPrivateEndpointSubnetResourceId`. |
| [Monitor private endpoint](../infra/platform/monitoring-private-link.bicep) | `MONITOR_RG` | Pass `privateLinkScopeName`, `dnsResourceGroupName`, `dnsVnetName` and the endpoint `subnetName` from the DNS plan. The [AMPLS subnet must be at least /27](https://learn.microsoft.com/en-us/azure/azure-monitor/fundamentals/private-link-configure#network-subnet-size). Verify the endpoint is approved and has a zone group linked to central DNS. Keep one AMPLS per connected DNS environment. |
| [Private registry](../infra/platform/container-registry.bicep) | Platform subscription | Use a unique `registryName` and an approved `resourceGroupName`. Pass the chosen `privateEndpointSubnetResourceId`, the central `privatelink.azurecr.io` resource ID as `privateDnsZoneResourceId`, and `logAnalyticsWorkspaceResourceId`. The DNS services endpoint subnet can host the registry endpoint if capacity and policy permit. Retain `loginServer`. |
| [Point-to-site VPN](../infra/platform/p2s.bicep) | `CONNECTIVITY_RG` | Pass the hub name, approved `authenticationMode`, resolver IP in `customDnsServers` and approved `vpnClientAddressPoolPrefixes`. Confirm the operator can use that authentication method before creating the gateway. |
| [Private Bastion](../infra/platform/bastion.bicep) | Platform subscription | Pass the hub parameters, workspace ID and approved Bastion VNet and subnet. Keep default-route propagation disabled on the Bastion hub connection. Verify Premium, private-only, IP-based connection and native tunnelling, with no public IP on Bastion. See the [Bastion Virtual WAN requirements](https://learn.microsoft.com/en-us/azure/bastion/bastion-faq#does-azure-bastion-support-virtual-wan) and [private-only prerequisites](https://learn.microsoft.com/en-us/azure/bastion/private-only-deployment). |

The [Microsoft Entra VPN audience](https://learn.microsoft.com/en-us/azure/virtual-wan/point-to-site-entra-gateway#azure-vpn-client-audience-values) is for supported Windows and macOS Azure VPN clients. Verify who can authenticate. If tenant-wide access is not approved, use a [custom audience with restricted app assignment](https://learn.microsoft.com/en-us/azure/virtual-wan/point-to-site-entra-register-custom-app). The [Linux preview client retired](https://learn.microsoft.com/en-us/azure/virtual-wan/azure-vpn-client-linux-retirement). For a Linux-only operator, agree an existing private path or a reviewed OpenVPN certificate setup. The VPN template can take approved public root certificate data in `vpnClientRootCertificates`. Private keys never belong in deployment parameters. Once deployed, download and import the [hub VPN profile](https://learn.microsoft.com/en-us/azure/virtual-wan/global-hub-profile), then check the client's actual routes and DNS, not just the gateway configuration.

- Set `authenticationMode = 'Entra'` using `entraTenantId` and `vpnClientAudience`.
- `Certificate` selects certificate-only OpenVPN. Supply the [approved public root](https://learn.microsoft.com/en-us/azure/virtual-wan/point-to-site-certificates-linux-openssl) as `{name, publicCertData}` in `vpnClientRootCertificates`. `publicCertData` is the base64 body with no PEM headers or line breaks. Omit the Entra values. Use a dedicated VPN CA and a separate client certificate for each approved device. Preserve revoked client thumbprints in `vpnClientRevokedCertificates` on each redeploy. Generate the EAPTLS profile and configure the [Linux OpenVPN client](https://learn.microsoft.com/en-us/azure/virtual-wan/point-to-site-vpn-client-certificate-openvpn-linux).
- `EntraAndCertificate` enables both methods. If upgrading an earlier deployment that used both, select this mode explicitly and preserve its roots and revocations. Verify the selected methods and the expected root list in the preview.

For a certificate-only lab, issue a short-lived client certificate on the approved client or signing system. To limit a disposable lab CA to one client, discard its signing key after issuing the client certificate. Renew by replacing the approved root and client certificate before expiry. Keep the client key and any completed `.ovpn` profile in a user-only directory outside the checkout. Upload only the public CA certificate. Verify that the leaf certificate is valid for TLS client authentication and matches its private key before creating the gateway. Set `P2S_GATEWAY_NAME` to the gateway name from the deployment output. Generate the profile in `PARAM_DIR` after the gateway has succeeded. The response contains a time-limited download URL and is credential material. Do not print it or share it in chat.

```bash
(
  set -euo pipefail
  umask 077
  az network p2s-vpn-gateway vpn-client generate --subscription "$PLATFORM_SUB" \
    --resource-group "$CONNECTIVITY_RG" --name "$P2S_GATEWAY_NAME" \
    --authentication-method EAPTLS --output json > "$PARAM_DIR/vpn-profile-response.json"
)
```

On Linux, use the `OpenVPN` profile in the archive, not the Azure VPN Client XML. Azure can use Windows path separators in the archive even when the client is Linux. Keep the Azure-generated server validation settings unchanged. Configure a dedicated client profile with no default route. If using NetworkManager, disable automatic routes and DNS on that profile, add only the approved lab prefixes and set the resolver IP and the DNS routing domains for this lab. Check those domains against any existing VPN before adding them.

For a first check, set `VPN_PROFILE` to the imported NetworkManager connection name, `RESOLVER_INBOUND_IP` to the resolver output, and `PRIVATE_ZONE` to a zone linked to the resolver VNet. Record the default route before connecting. On clients using `systemd-resolved`, compare a direct DNS query with a system query:

```bash
ip -4 route show default
nmcli connection up id "$VPN_PROFILE"
ip -4 route show default
ip -4 route get "$RESOLVER_INBOUND_IP"
dig +short @"$RESOLVER_INBOUND_IP" "$PRIVATE_ZONE" SOA
resolvectl --cache=no --type=SOA query "$PRIVATE_ZONE"
```

The default route must be unchanged and both queries must use the lab resolver. The system query should report the lab VPN interface. This proves the tunnel and DNS path, not private endpoint access. For endpoint acceptance, check the normal service hostname too. Route it or its lab-specific suffix to the resolver without taking over DNS for a service another VPN already handles. Use `nmcli connection down id "$VPN_PROFILE"` to disconnect just this lab VPN.

After a hub or gateway change, repeat the route and DNS checks. NetworkManager can show the profile as active even after the tunnel loses its address and routes on reconnect. If that happens, cycle only the lab profile and confirm the route again before diagnosing private DNS or service access.

**Gate:** A test client on the intended private network must resolve the normal platform service names to the deployed private endpoint IPs and reach those endpoints over TLS. For example, a request to `https://<registry-login-server>/v2/` can return `401` and still prove TLS reachability. An authorised repository pull separately proves authentication and data endpoint access. This registry requires [ACR-scoped Entra authentication](https://learn.microsoft.com/en-us/azure/container-registry/container-registry-disable-authentication-as-arm) and [ABAC repository permissions](https://learn.microsoft.com/en-us/azure/container-registry/container-registry-rbac-abac-repository-permissions), not an ARM-scoped token or the legacy `AcrPull` role. Verify operator VPN authentication and the route to the Bastion subnet. Verify the Bastion-to-host session in Phase 3, when a target exists. Do not temporarily enable public access to pass this gate.

### Verify private Log Analytics queries

Read back the Monitor endpoint's approved connection, DNS zone group and NIC addresses. From the lab VPN, resolve the normal [Logs API hostname](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/api/access-api) through `RESOLVER_INBOUND_IP`. Set `MONITOR_QUERY_IP` to the answer that matches the endpoint NIC and verify the route uses the lab VPN. Set `WORKSPACE_ID` to the target workspace's `customerId`, not its ARM resource ID. When another VPN already routes Azure Monitor DNS, pin the address for this request only. Keep TLS hostname verification enabled.

```bash
(
  set +x
  set -euo pipefail
  host=api.loganalytics.io
  token=$(az account get-access-token --subscription "$PLATFORM_SUB" \
    --resource "https://$host" --query accessToken --output tsv)
  printf 'header = "Authorization: Bearer %s"\n' "$token" |
    curl --disable --config - --noproxy '*' --silent --show-error --fail --max-time 35 \
      --resolve "$host:443:$MONITOR_QUERY_IP" --header 'Content-Type: application/json' \
      --data '{"query":"print PrivateLinkProbe = \"ok\""}' \
      --write-out '\nHTTPS peer: %{remote_ip}\n' "https://$host/v1/workspaces/$WORKSPACE_ID/query"
)
```

Expect the synthetic result `PrivateLinkProbe=ok` and the lab endpoint IP as the HTTPS peer. This verifies authenticated query access without requiring any ingested data. It does not verify private ingestion. Confirm the workspace still has public ingestion and query disabled.

If the HTTPS peer is the private endpoint but the query returns `PrivateLinkValidationFailedError`, do not treat successful DNS and TLS as proof of workspace access. Check that the endpoint is approved and targets the scope that links the workspace. Repeat the synthetic query from an authorised client in the endpoint VNet or a connected spoke to isolate the failing path. Compare the effective routes, hub routing intent and private endpoint subnet policies before attributing the failure to firewall SNAT. Keep public query access disabled and the scope in `PrivateOnly` mode throughout.

### Verify private registry reachability

Use `az acr show-endpoints` to get the global login and regional data hostnames. Read their [private endpoint NIC mappings](https://learn.microsoft.com/en-us/azure/container-registry/container-registry-private-endpoints#get-endpoint-ip-configuration) and check that both normal hostnames resolve through the lab resolver to those exact addresses. Test from the intended client. If another VPN handles the same DNS suffix, pin the verified private IP for the diagnostic HTTPS request only, with TLS hostname verification enabled. A `401` from the private registry's `/v2/` endpoint is the expected unauthenticated challenge. The public endpoint must deny access. A successful Entra token exchange confirms registry authentication, not repository access. Use an approved repository-scoped role and canary artefact for a pull test.

### Verify private Bastion reachability

Read back Premium, private-only mode and the absence of a public IP. Confirm that the Bastion subnet has no UDR and its hub connection disables default-route propagation. Read `properties.dnsName` from the Bastion resource and resolve it through the lab resolver. The resolved address must be in the approved `AzureBastionSubnet` prefix. On a split-tunnel client with manual routes, include only that prefix in the lab VPN profile. Verify that HTTPS to the Bastion hostname uses the private IP, with TLS verification enabled. A successful HTTPS response proves access to Bastion, not an RDP or SSH session. Validate the session with the actual target in Phase 3.

## Phase 2: Vend and export the edge spoke

Populate `edge-network.json` using the [spoke example](../infra/spoke/edge-network.example.bicepparam). Use the hub's actual firewall private IP, the resolver IP, and the reviewed Bastion and VPN prefixes. Leave `localBoxPlatformEgressConfigured` off until the platform rule review passes. The plan must show the edge network, its workload and registration groups, the hub connection and applicable DNS links, but no VM or public IP.

```bash
sub_deploy what-if "$EDGE_SUB" "$LOCATION" edge-network \
  infra/spoke/edge-network.bicep --parameters "@$PARAM_DIR/edge-network.json"
# After approval:
sub_deploy create "$EDGE_SUB" "$LOCATION" edge-network \
  infra/spoke/edge-network.bicep --parameters "@$PARAM_DIR/edge-network.json"

bash scripts/export-spoke-params.sh \
  --spoke-sub "$EDGE_SUB" --spoke-rg "$NETWORK_RG" --spoke-vnet "$VNET" \
  --dns-sub "$PLATFORM_SUB" --dns-rg "$DNS_RG" \
  --consumer infra/spoke/edge-localbox-platform-private-endpoints.bicep \
  --out "$PARAM_DIR/localbox-endpoints.bicepparam"
```

The exporter reads Azure but does not modify it. It writes only `spoke` and `privateDnsZoneIds` as parameters. Reconcile those values with the approved network. Keep the generated file outside the checkout and treat it as replaceable. Capture `hostSubnetResourceId`, `privateEndpointSubnetResourceId`, `hostNsgResourceId`, `routeTableResourceId`, and the hub connection and DNS link IDs. To enable additional host NSG ports after approval, reconcile the spoke parameter or use the [standalone NSG leaf](../infra/spoke/edge-localbox-egress-host-nsg.bicep) for a scoped change. Read back the firewall policy and effective traffic separately.

**Gate:** Before deploying a host, confirm the two live subnets have the expected NSGs, the firewall UDR, `defaultOutboundAccess = false` and `privateEndpointNetworkPolicies = Enabled`. Verify the hub connection and the five baseline DNS links against the deployment outputs. Control-plane readback does not prove how a running host or nested guest will route traffic.

## Phase 3: Split-region LocalBox host and nested infrastructure

**Use the three-node, no-witness path for this private lab.** The earlier Azure Local 2610 lab (`12.2610.1004.41`) completed service Validate and Deploy through staged ARM deployments with vault public access disabled. It used an existing private deployment vault, three AD-backed nodes and majority quorum without a cloud witness. Private DNS or an ARM-only preview is not evidence that a new instance will pass.

Treat that build as historical evidence, not an image pin for a new deployment. Verify the currently offered solution and composed ISO in the target subscription's registration-region catalogue after registering the Azure Local provider. The published [release table](https://learn.microsoft.com/en-us/azure/azure-local/release-information-23h2) lists superseding builds. Match the ISO to the selected solution and verify the publisher checksum before use.

Microsoft's [Private Link guidance](https://learn.microsoft.com/en-us/azure/azure-local/deploy/deploy-private-endpoints-no-proxy-no-gateway#considerations-for-private-endpoint-deployment-on-azure-local) documents public access during the standard connected bootstrap. The [portal flow](https://learn.microsoft.com/en-us/azure/azure-local/deploy/deploy-via-portal) excludes selecting an existing vault with a private endpoint. Do not use the portal wizard, run the stock all-in-one template, or substitute a two-node cloud witness. The [ARM parameter reference](https://learn.microsoft.com/en-us/azure/azure-local/deploy/deployment-azure-resource-manager-template#arm-template-parameters-reference) permits an empty witness type for a cluster that does not have two nodes. The result is empirical lab evidence, not a support statement. Microsoft documents [virtualised Azure Local deployments](https://learn.microsoft.com/en-us/azure/azure-local/deploy/deployment-virtual) for education and demonstration only, without Microsoft Support.

Keep the vault and diagnostic account public access disabled throughout. Keep Shared Key disabled on storage. [Azure Local firewall requirements](https://learn.microsoft.com/en-us/azure/azure-local/concepts/firewall-requirements) still apply. Azure Local does not support Arc Private Link scopes, so the agents and Resource Bridge need the prescribed public destinations through the reviewed firewall. If the private sequence fails for the selected release, stop on the exact error. Do not open access or relax policy to make the validator pass.

### Provision private prerequisites

Preview and deploy [`localbox-platform-prereqs.bicep`](../infra/localbox/localbox-platform-prereqs.bicep) to `ARC_RG` with unique vault and diagnostic storage names. Keep `enabledForTemplateDeployment = false`. Azure rejects enabling it with `networkAcls.bypass = 'None'`. That setting controls [ARM retrieval of deployment parameters](https://learn.microsoft.com/en-us/azure/azure-resource-manager/templates/key-vault-parameter), not [ARM writes of secret child resources](https://learn.microsoft.com/en-us/azure/key-vault/general/network-security). The earlier lab had template retrieval enabled. Prove the stricter configuration at the credential and service validation gates rather than assuming it behaves identically. Read back vault public access, bypass and the diagnostic audit destination. No cloud-witness account or secret is created.

If the diagnostic account, retention and lock already succeeded but vault creation failed, keep them. Preview the [vault and audit leaf](../infra/localbox/modules/deployment-vault.bicep) using the verified diagnostic account ID, then apply it separately after approval. Do not remove the lock or replay the storage account to recover the vault.

Export the actual `keyVaultId` and `diagnosticStorageId` as `DEPLOYMENT_VAULT_ID` and `DIAGNOSTIC_STORAGE_ID` in the deployment shell. Confirm that `ENDPOINT_RG` exists and the operator can join the edge subnet and central zones. Keep this operator-owned fragment as `localbox-endpoints.operator.bicepfrag` in the protected parameter directory. It is not a standalone deployment file.

```bicep
param targetResourcesReady = true
param targetResourceIds = {
  deploymentVault: readEnvironmentVariable('DEPLOYMENT_VAULT_ID')
  diagnosticBlob: readEnvironmentVariable('DIAGNOSTIC_STORAGE_ID')
}
```

Compose a separate effective file in the same directory to preserve the generated `using` path. Rebuild that file after any re-export. Do not edit the export in place. Preview and apply to the approved endpoint-owning group in the edge subscription. Azure CLI uses the parameter file's `using` path, so omit `--template-file`.

```bash
(
  set -euo pipefail
  umask 077
  {
    cat "$PARAM_DIR/localbox-endpoints.bicepparam"
    printf '\n'
    cat "$PARAM_DIR/localbox-endpoints.operator.bicepfrag"
  } > "$PARAM_DIR/localbox-endpoints.apply.bicepparam"
)
az deployment group what-if --subscription "$EDGE_SUB" --resource-group "$ENDPOINT_RG" \
  --name localbox-endpoints --parameters "$PARAM_DIR/localbox-endpoints.apply.bicepparam" --no-prompt true
```

Use the same scope and parameters with `az deployment group create` only once the endpoint plan is approved.

Check both endpoint connections are `Approved`. Match the lab resolver's answers for the normal vault and Blob hostnames with their endpoint NIC addresses. Add only the approved endpoint subnet to the lab VPN routes if the client uses manual routes. Do not replace another VPN's vault or Blob DNS suffixes. A TLS-verified authentication challenge from the private IP proves reachability, not data permissions. For Key Vault, an authenticated `ForbiddenByRbac` over the private endpoint and `ForbiddenByConnection` over the public endpoint distinguish the two controls without creating a secret or changing a role. Verify audit delivery separately.

### Deploy and verify the outer host

Use the [host example](../infra/localbox/main.governed-localbox.example.bicepparam) to supply `hostSubnetResourceId`, `computeLocation`, `azureLocalInstanceLocation`, `azureLocalResourceGroup` and a region-valid pinned image. The two [Esv6 host sizes](https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/memory-optimized/esv6-series) require Accelerated Networking. Review `vmSize` and `dataDiskSizeGiB` against the [three-node capacity budget](fidelity-and-sizing.md#outer-host-capacity-for-three-nodes). Review the lab's Standard VM security type, patching and disk retention. Supply the password through the approved secure channel, never as a literal in shell history or JSON. In the live `.bicepparam` use `readEnvironmentVariable('LOCALBOX_ADMIN_PASSWORD')` without the example's offline fallback so a missing secret fails at compilation. Do not print or save compiled parameters. Set `hostPlanApproved = true` only after verifying the subnet hand-off and owner approval. Leave `enableBootstrap = false` unless the host-local command has been staged and reviewed.

The host uses the explicit `Standard` security type on Compute API `2025-11-01` or later, as documented in the [Trusted Launch FAQ](https://learn.microsoft.com/en-us/azure/virtual-machines/trusted-launch-faq#can-i-disable-trusted-launch-for-a-new-vm-deployment). An older API can pass `what-if` and still reject `Standard` at apply. If the current API reports a feature requirement, check the exact subscription and obtain separate approval before enabling any subscription feature. Never omit `securityType` to get past this error. On partial success, retain the approved NIC and confirm the VM and disks are absent before retrying.

```bash
az deployment group what-if --subscription "$EDGE_SUB" --resource-group "$WORKLOAD_RG" \
  --name localbox-host --parameters "$PARAM_DIR/localbox-host.bicepparam" --no-prompt true
# After approval:
az deployment group create --subscription "$EDGE_SUB" --resource-group "$WORKLOAD_RG" \
  --name localbox-host --parameters "$PARAM_DIR/localbox-host.bicepparam" --no-prompt true
```

From a VPN-connected client, connect through private Bastion using the host's **private IP address**, as required for targets across the Virtual WAN hub. Use `nicResourceId` as `HOST_NIC_ID` and inspect `az network nic show-effective-route-table --ids "$HOST_NIC_ID" --subscription "$EDGE_SUB"` while the VM runs. Verify the default firewall route and more-specific private and operator routes. Check `ipConfigurations[].publicIpAddress` separately with `az network nic show` to confirm there is no public IP association. Check the host's resolver and private service access separately from the nested network.

For a [Linux native client](https://learn.microsoft.com/en-us/azure/bastion/connect-vm-native-client-linux#connect-to-a-vm---tunnel-command), use an IP-based Bastion tunnel and an unused loopback port. Keep TLS verification on. Verify the Windows RDP certificate against the guest before trusting it for subsequent sessions. For an authentication-only probe, correlate the result with the matching Windows RemoteConnectionManager event `1149`. A listening local port proves neither RDP authentication nor desktop access. Close the tunnel after the test. Check guest DNS and TCP/443 to both private endpoints separately. These checks do not verify vault permissions, audit delivery or any nested node path.

For SSH automation, check that a minimal read-only command returns output after host-key verification and user authentication. If the command hangs after authentication, retry the read-only probe without OpenSSH connection multiplexing (`-o ControlMaster=no -o ControlPath=none`) before investigating PowerShell Direct or changing network policy. This recovered command execution against the Windows host in the lab. Keep the host key pinned and close the temporary tunnel after the probe.

### Stage and verify the install media

1. Have the owner accept the licence and privacy terms for the [selected Azure Local ISO](https://learn.microsoft.com/en-us/azure/azure-local/deploy/download-23h2-software). Record the catalogue's solution version, composed image version, filename and SHA-256. A filename can retain an older version number. Use the catalogue mapping and publisher checksum, not the filename alone.
2. Verify the local file's SHA-256 and recheck the lab-only VPN and private Bastion routes. If SSH is already available through private Bastion, use [SFTP via the IP-based Bastion tunnel](https://learn.microsoft.com/en-us/azure/bastion/vm-upload-download-native#upload-and-download-files---ssh-and-rdp) with an unused loopback port and the guest SSH host key verified out of band. Do not enable a listener, expand ingress or accept an unverified key to make the copy work.
3. Check actual free space on the Windows volume. A 1 TiB managed OS disk does not mean `C:` was expanded to fill it. Copy to a dedicated staging directory accessible only to Administrators and SYSTEM. Use a new `.partial` file, verify its byte length and `Get-FileHash -Algorithm SHA256` on the host, then rename it without replacing an existing ISO. Preserve an interrupted or mismatched copy for inspection rather than silently overwriting it.
4. Record the host hash, final path and unmounted state. Close the transfer tunnel and check the unrelated VPN and default route are unchanged. Staging does not authorise mounting the media, installing Hyper-V or preparing any disk. The optional host extension does not supply media or automate this lifecycle.

### Prepare and register the nested nodes

1. Preview the [Hyper-V role and management tools](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/get-started/install-hyper-v) as a separate host change. Check guest processor virtualisation support, pending reboots and active sessions. Run `Install-WindowsFeature -Name Hyper-V -IncludeManagementTools` without automatic restart. Capture `Success` and `RestartNeeded` before requesting any reboot. If private access drops during a requested restart, check the last boot time after reconnecting rather than sending another restart. Verify `vmms`, `Get-VMHost`, the unmounted ISO and unchanged raw data-disk identities before proceeding. This step does not create switches, pools or guests.
2. Map each approved Azure data disk to a stable Windows disk identity before creating the host storage pool. For [NVMe-backed disks](https://learn.microsoft.com/en-us/azure/virtual-machines/enable-nvme-remote-faqs), do not use the Windows disk number as the Azure LUN. Exclude the boot/system disk and check poolability and free-space reserve against the [full VHD budget](fidelity-and-sizing.md#outer-host-capacity-for-three-nodes). Review the separate Windows Server media and licence for the AD guest. Prepare three Azure Local guests and the dedicated AD domain, deployment OU and lifecycle management (LCM) user with new credentials.
   - Verify `IsBoot` and `IsSystem` with `Get-Disk` before selecting any `Get-PhysicalDisk` objects. `CanPool` alone is not an exclusion check: the boot NVMe disk can also appear poolable. Pass only the explicitly matched data disk objects to `New-StoragePool`.
   - If the OS partition needs expansion, inspect `Get-PartitionSupportedSize -DriveLetter C` and resize only to its reported `SizeMax`. Stop if the supported size is below the required capacity. Do not remove adjacent partitions to meet the capacity target. Record the layout before resizing and verify the non-OS partitions and raw data disk identities afterwards.
   - On a new offline guest OS VHD, inspect `Get-Partition` immediately after GPT initialisation. The storage provider can create an MSR automatically. Verify the approved EFI, MSR and Windows layout before applying the image rather than blindly adding another MSR. Never use an existing host disk for this check.
   - Microsoft's [AD preparation script](https://learn.microsoft.com/en-us/azure/azure-local/deploy/deployment-prep-active-directory) and [manual PowerShell delegation](https://learn.microsoft.com/en-us/azure/azure-local/plan/configure-custom-settings-active-directory#assign-permissions-using-powershell) use `ActiveDirectorySecurityInheritance::All` on the `GenericAll` BitLocker rule. This grants the LCM user full control on the dedicated deployment OU itself so it can delegate computer creation to the new Cluster Name Object (CNO) when the CNO is not prestaged. Verify that neither the parent OU nor the domain root has any explicit or inherited ACEs for the LCM account.
3. Review non-overlapping nested prefixes, virtual switches, adapters, infrastructure IP pool, guest DNS and approved SNAT. Azure does not learn guest prefixes from the host subnet, and the outer NIC does not enable IP forwarding. Verify guest DNS forwarding, private endpoints and gateway reachability. Apply the [separately approved bootstrap egress](#preview-and-approve-bootstrap-egress) before Arc onboarding. The earlier lab needed a Windows Firewall echo rule on the internal Hyper-V gateway interface, scoped to the node and infrastructure pool sources. Do not open it on the outer interface.
   - Verify each Hyper-V trunk's `OperationMode`, `NativeVlanId` and numeric `AllowedVlanIdList` against the network plan. `Get-VMNetworkAdapterVlan` exposes `AllowedVlanIdList` as integers, not the range string passed to `Set-VMNetworkAdapterVlan`. A string comparison can report a mismatch after the adapter and disks were already created. Read back the live VM and disk identities before retrying any provisioning step.
   - Open PowerShell Direct sessions by VM ID just before guest credential changes. A session held open across other guests' role installs or reboots can be invalid by the time it is reused. After a failure, reconcile the checkpoint and verify which credential is current before retrying; do not blindly repeat the rotation.
4. Compare the [required resource providers](https://learn.microsoft.com/en-us/azure/azure-local/deploy/deployment-arc-register-server-permissions#azure-prerequisites) with the target subscription. Register only missing, approved providers. Use the VM's `registrationTarget`, not its compute region. Register the three machines to Arc with the same pinned OS and solution release. Use approved interactive authentication without copying the operator's ARM token onto the nodes. Verify actual Arc identities, private DNS and TLS from the nodes and the operator, then follow the staged cluster sequence below. Do not offer disks to the cluster until each approved raw data disk has been matched to its guest identity and the OS disks have been excluded.

### Preview and approve bootstrap egress

Compare the [Azure Local regional endpoint list](https://learn.microsoft.com/en-us/azure/azure-local/concepts/firewall-requirements#required-firewall-urls-for-azure-local-deployments) with the live firewall rules. Include the required Arc, Azure Local licensing and diagnostics, and Resource Bridge dependencies. The registration region drives regional endpoints, not the outer host's compute region. Use the actual host private IP as the single `/32` source. Verify the default UDR to the firewall and existing NSG port permissions. After a host or NIC lifecycle change, check the source address again before reusing the rule.

The platform owner prepares `localbox-bootstrap-egress.json` from the [example inputs](../infra/platform/network/localbox-bootstrap-egress.example.bicepparam). Use a new rule collection group and an unused priority. List reviewed exact HTTPS names and, where needed, separate exact HTTP certificate-validation names. Do not add a wildcard, service-tag, IP-range or TLS-inspection exception. [Azure Firewall Standard matches hostnames](https://learn.microsoft.com/en-us/azure/firewall/rule-processing#network-rules-and-application-rules), not URL paths. A suffix-wide requirement or a path on a general-purpose hostname needs a separate design and approval. Keep the vault and diagnostic Blob on their private paths.

```bash
rg_deploy what-if "$PLATFORM_SUB" "$CONNECTIVITY_RG" localbox-bootstrap-egress \
  infra/platform/network/localbox-bootstrap-egress.bicep \
  --parameters "@$PARAM_DIR/localbox-bootstrap-egress.json" \
  --validation-level Provider --result-format FullResourcePayloads --no-pretty-print
```

Approve the exact source, protocols, destinations and group change. The first preview should create only the dedicated rule collection group under the existing policy, with no change to shared rules, NSGs or routing. Apply the same inputs in Incremental mode only after approval. Re-preview on drift. Read back the live group and verify an allowed destination and an unrelated denial with firewall logs. Repeat from the nested nodes after SNAT and DNS are ready. A successful preview or host test does not verify end-to-end coverage. Resolve remaining endpoint gaps before onboarding or running service Validate.

Inspect the Environment Checker endpoint manifest installed with the node image for the registration region, as well as the published list. The checker can treat some HTTP error responses as proof of connectivity. Check failures and redirects against effective firewall rules rather than assuming any HTTP response proves access. The standalone checker writes diagnostic reports and Windows events. For an inspection that must leave the node unchanged, probe the installed manifest targets without running the checker or Arc initialisation. Record that result as a preflight, not as service validation.

### Stage the cluster through ARM

Deploy each leaf in `ARC_RG` with the exact approved parameters. Use `rg_deploy` for ARM JSON parameters, or `az deployment group` directly when a `.bicepparam` supplies the `using` path. Preview each stage, inspect the resource changes and apply separately. The stages must reference the same dedicated vault and the same three Arc machines. Check the vault still has public access disabled before each phase and after failures.

Use the [cluster settings example](../infra/localbox/localbox-cluster-settings.example.bicepparam) as a field map. Its network, encryption and observability values are illustrative. The validated configuration, not those example values or the prior lab's identities, is the input to Deploy.

| Stage | Template and required proof |
| --- | --- |
| Platform roles | Use [the platform role leaf](../infra/localbox/localbox-arc-platform-roles.bicep) with the actual provider and node principal IDs. Verify RG-scoped Azure Local roles and vault-only Secrets User grants. |
| Credentials | Use [the credential leaf](../infra/localbox/localbox-cluster-credentials.bicep) to write exactly the two named secret children via ARM. Follow the [parameter example](../infra/localbox/localbox-cluster-credentials.example.bicepparam) and remove both offline fallbacks in the live copy. Inject the approved cluster-node administrator and unqualified LCM credentials into the deployment process from secure storage. Base64 is not encryption. Do not save or print the values, encode them on the command line, or reuse credentials from another cluster. |
| Cluster shell | Use [the shell leaf](../infra/localbox/localbox-cluster-shell.bicep) to create the cluster's managed identity and edge-device resources. Read back that exact identity before creating its [vault-only Secrets User grant](../infra/localbox/localbox-cluster-vault-role.bicep). |
| Service validation | Use [deployment settings](../infra/localbox/localbox-cluster-settings.bicep) with `deploymentMode = 'Validate'`. This writes an Azure resource and runs the service validator. Require both ARM success and service-reported validation success with no failed or in-progress required steps. |
| Service deployment | Preview the same settings and configuration with only `deploymentMode` changed to `Deploy`. Apply only after reconciling the validated configuration. Require service-reported deployment success. Do not rerun Validate blindly after a Deploy failure. |

For role assignments, provider what-if can omit `properties.principalType` even when the template sets it. Match the previewed principal ID, role definition and exact scope for each grant. Keep `ServicePrincipal` explicit in the template and require it on independent ARM readback after apply. An explicitly different type in the preview is a mismatch, not an omission.

If the settings resource fails before it publishes a validation step tree, inspect the ARM deployment operations. An HTTP `409 Conflict` with `PostArcNotificationFailed` can occur even when the target Arc machine and its Azure Local extensions report healthy. Preserve the correlation and operation IDs. An empty step tree is not a validation pass or evidence of a specific firewall denial. Do not submit Deploy.

Arc Guest Notification Service also uses regional `azgn-*.servicebus.windows.net` relays over HTTPS. With an exact-name egress policy, allow the reviewed shard FQDNs, not the wildcard. An allow for `guestnotificationservice.azure.com` alone does not cover those relays. Check the destination and adjacent errors in `himds.log`, then verify TLS and the agent's relay connection from each node. `azcmagent` reporting `Connected` does not prove the relay works.

On Azure Local `2610`, Arc Resource Bridge connectivity checks probe Microsoft-owned Geneva monitoring endpoints: `*.prod.hot.ingest.monitor.core.windows.net`, `*.prod.warm.ingest.monitor.core.windows.net`, `*.prod.microsoftmetrics.com` and `*.dp.prod.appliances.azure.com`. Separately, Azure Relay Hybrid Connections delivers inbound Cluster Connect callbacks via outbound WebSocket connections to dynamic rendezvous hosts at `wss://<dc-node>.servicebus.windows.net:443`. Resource Bridge `clusterCredentials` synchronisation needs `*.servicebus.windows.net:443` even when the exact Guest Notification Service shards are allowed. Review and approve these suffix-wide dependencies separately from the exact-name bootstrap rules. Keep broad Azure Storage wildcards such as `*.blob.core.windows.net` and `*.core.windows.net` closed.

Set `eceSecretName` explicitly on both deployment settings secret references: `LocalAdminCredential` and `AzureStackLCMUserCredential`. Without the local administrator alias, `InitializeEceLite` can report missing `LocalAdminCredential` even when both vault secrets exist and are enabled. ARM Provider what-if can return `NoChange` when these aliases change on `deploymentSettings/default` or when `deploymentMode` switches from `Validate` to `Deploy`. Pair the single-resource preview with compiled-template verification and an immediate live ARM readback after the `PUT`. Confirm both aliases and the intended `deploymentMode`.

Azure Local `Validate` step `[52]` (`Azure Local Network Storage Connection`) sets temporary storage VLAN IDs and manual IPv4 addresses on storage adapters. It can leave them behind after a post-domain-join reboot or restart, or even after a successful validation pass. Before retrying `Validate` or submitting `Deploy`, inspect the storage adapters and reset them to `VlanID = 0` with no manual or DHCP IPv4 addresses. Leave the outer Hyper-V trunks untouched.

Discover the deployment-settings resource ID and inspect mode, aliases and status without dumping service diagnostics or configuration secrets:

```bash
az resource show --subscription "$EDGE_SUB" --ids "$CLUSTER_SETTINGS_ID" \
  --api-version 2025-09-15-preview \
  --query 'properties.{arm:provisioningState,mode:deploymentMode,aliases:deploymentConfiguration.scaleUnits[].deploymentData.secrets[].eceSecretName,validation:reportedProperties.validationStatus.status,deployment:reportedProperties.deploymentStatus.status}'
```

Verify majority quorum with no witness, the three nodes, Resource Bridge and the custom location. Check BitLocker on each OS boot volume (`C:`) and each CSV data volume independently against the approved settings. On nested Azure Local `2610` guests, step `[0.29]` can report success while `C:` is `FullyDecrypted` and CSVs are `FullyEncrypted`. Verify SMB encryption at cluster and share scope. The global `EncryptData` from `Get-SmbServerConfiguration` remains `False` by design and is not the acceptance test. Check audit delivery separately from the diagnostic setting. Record the authorised custom location and logical network IDs for AKS only after acceptance.

Once the nested guests and logical network exist, verify the route and DNS from a representative nested client. Resolve the normal service FQDNs to the intended endpoints, confirm the endpoint connections are approved and test authenticated service access. Confirm one authorised and one denied Internet destination in the firewall logs. A private DNS answer alone is not an access test. Repeat from an intended pod after AKS is ready.

On the Windows outer host use Python and PowerShell Direct. Enter existing credentials at the prompt, not in the command line. Use all expected node names and the actual MOC location. `Inspect` is read-only.

```powershell
python scripts/localbox/platform_health.py host --cluster edge-cluster --moc-location moc-location `
  --peer NODE-A --node NODE-A --node NODE-B --node NODE-C --smb-guest FILES-A --smb-share edge-data
```

**Gate:** All HCI nodes up, expected MOC membership, healthy S2D pool, CSVs online and adequate free space. Inspect SMB encryption settings if the share guest is ready. If a known node is missing in MOC, repair only after review. Repeat the host command with `--action RepairMoc --target NODE-B --intent-id change-123` and the correct peer. Pre-create the local administrator-only `C:\ProgramData\GovernedLocalBox\Operations` directory. If an intent is pending, independently reconcile membership before any retry. Do not delete the record to make the command run.

## Phase 4: Edge workloads and private projection

1. Deploy [`aks-arc-cluster.bicep`](../infra/edge-ai-iot/aks-arc-cluster.bicep) in the selected AKS resource group with the actual `customLocationId` and `logicalNetworkId`, approved admin groups and network values, and supported Kubernetes version and key. Read back Arc connection and OIDC, both worker pools, the inference taint, allocatable resources and system requests. Verify approved identity and namespace before using each Kubernetes context.
2. Bind an existing Linux probe pod to a PV provisioned for the authorised share. After verifying share encryption, use the read-only Kubernetes mount check. Use a test identity and separate non-sensitive fixture for any write, restart and readback acceptance test.

```bash
python3 scripts/localbox/platform_health.py smb-csi --context "$AKS_CONTEXT" \
  --namespace edge-observability --pod share-check --container probe --mount-path /mnt/share
kubectl --context "$AKS_CONTEXT" get nodes -L sku
```

3. Pass the [operator-owned Gateway and Foundry prerequisites](#foundry-extension-prerequisites-and-caller-authorisation), then install and verify the extensions and model. A real GPU cutover follows the [separate sizing and hardware gates](fidelity-and-sizing.md).
4. Deploy [private IoT Hub](../infra/edge-ai-iot/iot-hub.bicep) in the approved edge workload group with a unique name, the private endpoint subnet and both central IoT zone IDs. Use the spoke's compute region for the endpoint. Apply the [zone-group leaf](../infra/spoke/edge-iot-hub-dns.bicep) to the actual `pe-<hub-name>` in its owning group. Check normal hostname resolution and connection from the intended publisher, public rejection, CA-signed canary enrolment, allowed twin updates and a rejected out-of-policy payload at the application boundary.
   - Inspect policy-managed diagnostic settings before connecting the first canary. Leave those settings untouched and use only synthetic canary identities and data.
   - IoT Hub does not check certificate revocation lists (CRLs). To contain a device, disable its registry entry using the exact `ETag` and verify that reconnect is denied. A compromised CA requires a CA trust rollover.
   - For health-only twin patches, omit untouched keys such as `release`. Sending `null` deletes the key.
   - Isolate the Python device SDK in a virtual environment with `azure-iot-device==2.14.0` and `paho-mqtt==1.6.1`. This SDK version is incompatible with `paho-mqtt` 2.x.
5. Deploy [health monitoring](../infra/edge-ai-iot/private-monitoring.bicep) with the cluster's actual OIDC issuer. Seed [Container Insights resources](../infra/edge-ai-iot/aks-insights.bicep) with `deployExtension = false`. From the AMPLS resource group, deploy [`ampls-links.bicep`](../infra/edge-ai-iot/ampls-links.bicep) using the health and Container Insights workspace and DCE IDs. If enabling Managed Prometheus, read the AMW defaults from `az resource show --ids "$AMW_ID" --subscription "$EDGE_SUB" --query properties.metrics.defaultIngestionSettings`. Pass `dataCollectionRuleResourceId` to `private-monitoring.bicep` as `amwDefaultDcrResourceId` for publisher RBAC. Pass `dataCollectionEndpointResourceId` to `ampls-links.bicep` as `amwMetricsDceResourceId` for Private Link. Validate DCE private DNS resolution and publisher scope before sending data.

```bash
kubectl --context "$AKS_CONTEXT" apply -f infra/edge-ai-iot/container-azm-ms-agentconfig.yaml
kubectl --context "$AKS_CONTEXT" --namespace kube-system get configmap container-azm-ms-agentconfig
```

Only then apply the reviewed `aks-insights.bicep` deployment with `deployExtension = true` and an exact `extensionVersion`. It uses a `SystemAssigned` identity and `<not_used>` protected-setting placeholders for AAD auth. The `amalogs.scheduleOnTaintedNodes = true` setting enables the chart's built-in `tolerationsUnrestricted` for `NoSchedule`, `NoExecute` and `PreferNoSchedule` so collectors cover tainted inference nodes. Verify a Ready collector DaemonSet pod on every Linux node and verify that the collector Deployment is Ready. If a platform policy automatically installs a different collector, resolve that policy conflict before activation.

`Microsoft.AzureMonitor.Containers` emits built-in `Heartbeat` rows. Allow these for agent health in the AKS Container Insights workspace only. Never admit them in the health workspace or use them as a positive control. `collect_all_kube_events = false` disables Normal events. Omitting the event stream from the DCR excludes Warning and Error events as well. Send a synthetic allowed sample and confirm receipt over Private Link. Use isolated, uniquely marked test events and log messages to verify excluded categories are absent in the same query window. An empty table without a positive control is not evidence of filtering.

### Foundry extension prerequisites and caller authorisation

Before installing `Microsoft.CertManagement` or `Microsoft.Foundry`, discover the compatible extension versions and prepare a single-tenant Entra application. Checksum-verify and stage the operator-applied Gateway API and Inference Extension CRDs and Istio charts from the operator workstation. Do not open GitHub or Google Cloud Storage (GCS) egress on the edge host for these artefacts. Confirm the firewall permits the remaining reviewed sources, or pre-stage approved images and compatible OCI artefacts in Connected Registry. Test synchronisation and a pull from the actual cluster. Do not assume a local image tag covers external chart or manifest dependencies. Apply these operator-owned prerequisites in order:

1. Install the Kubernetes Gateway API CRDs at `1.4.0`.
2. Install the Gateway API Inference Extension CRDs at `1.5.0`.
3. Deploy Istio `1.31.4` from the approved charts and images. The released charts read `env.ENABLE_GATEWAY_API_INFERENCE_EXTENSION=true`, not `pilot.env.ENABLE_GATEWAY_API_INFERENCE_EXTENSION`. Verify that the Istio `GatewayClass` is `Accepted` and a test `Gateway` is `Programmed`. Do not install the extensions against a missing or non-functional controller.

When mirroring operator-staged Istio and test-caller images into a private ABAC-enabled Azure Container Registry, use a pull-only repository scope map. Grant `content/read` only on the exact mirrored repositories rather than using broad registry credentials.

Deploy [`foundry-extensions.bicep`](../infra/edge-ai-iot/foundry-extensions.bicep) with pinned versions and the configured cache budget. If a compatible certificate extension already exists, set `installCertificateManagement = false` and validate the shared extension. Apply [cluster-scoped identity roles](../infra/edge-ai-iot/foundry-identity-roles.bicep) to the actual principals. Verify the installed schema, workload placement and local block RWO model registry PVC before deploying a CPU ONNX model.

- Under nested virtualisation, the default `model-store-auth` CPU budget can starve Python `exec` liveness and readiness probes. The post-install auth-probe hook can then fail with `BackoffLimitExceeded`. Verify `model-store.registry.auth.resources` against the pinned chart and pass the overrides through `verifiedFoundrySettings` in `foundry-extensions.bicep`. For example, request `250m` CPU and `256Mi` memory and set limits of `1000m` CPU and `512Mi` memory. Do not patch generated pods or edit chart templates.
- If a failed `Microsoft.Foundry` extension must be force-deleted, check `foundry-local-operator` before reinstalling. Verify that no orphaned `inference-operator-maintenance-upgrade` ConfigMap with `intent: Uninstall` or terminated operator pods from the previous install remain. The stale ConfigMap pauses `StoreModel` cache writes and can cause the `inference-operator-maintenance-upgrade-pause` hook to fail with `BackoffLimitExceeded` during an Arc-managed Helm upgrade or rollback. The bound RWO model-store PVC can be preserved.
- Connected catalogue sync requires `ai.azure.com:443`. For public Azure ML weights, `StoreModel` calls the Model Registry API at `eastus.api.azureml.ms:443`. The `/modelregistry/v1.0/registry/models/nonazureaccount` response identifies the exact Microsoft-managed public Blob host for the asset. Allow that host on `443`, not `*.blob.core.windows.net` or `*.core.windows.net`. Verify that diagnostic storage still resolves to its private endpoint IP.

For cold-cache acceptance, start from an empty pre-write `StoreModel` baseline. Capture the Job controller's `Completed` event and verify that `StoreModel` reaches `Available` with a populated `storeRef`. Verify the configured cache Job memory request and limit separately. The `StoreModel` controller deletes completed cache Jobs promptly, so record whether you captured the actual Job spec and `Complete` condition rather than inferring them from the configuration.

Check `ModelDeployment` replica readiness, the Pod `Ready` condition and the named `inference` container's requests and limits separately. A single ready replica (`1/1`) can have `3/3` containers Ready because Foundry adds `nginx-sidecar` and `entra-sidecar` alongside `inference`.

The extension's `satAuth.enabled` and `satAuth.audience` enable Service Account Token support cluster-wide. They authorise no caller. For each model, opt in under `ModelDeployment.spec.authenticationMethods` with `method: serviceAccountToken`, then bind `GeneralInferenceUser` to specific `authorizedSubjects` by `serviceAccountName` and `serviceAccountNamespace`. The calling workload projects a token for the configured audience. Follow the [SAT configuration reference](https://learn.microsoft.com/en-us/azure/azure-sovereign-clouds/private/foundry-local/how-to-configure-service-account-token-authentication).

Distribute only Foundry's public internal CA certificate to the intended callers with a narrowly scoped `trust-manager` `Bundle`. Never export private keys or disable certificate verification with `curl -k`. Use the same internal HTTPS endpoint and path with strict CA verification for all four SAT checks: allowed caller (`200` with a valid completion), wrong subject (`403`), missing authorisation (`401`) and wrong audience (`401`).

## Teardown: prove the ownership boundary

1. Stop publishers, drain or export retained application state and revoke or disable device identities as approved. Remove optional application and extension deployments, then the AKS Arc cluster, using service-supported deletion so local resources and ARM registrations reconcile. Retain the Arc bridge until its downstream resources are removed.
2. Snapshot the exact shared resource IDs, subnet policy, NSGs, default route, hub connection, baseline DNS links and shared AMPLS scope. Use a separate protected evidence location. Remove edge-owned scoped AMPLS links and endpoint zone groups or endpoints only when their targets are retired. Keep central zones and baseline VNet links. Do not delete shared resource groups, use Complete mode against the spoke, or delete the platform vWAN connection as a workload cleanup step.
3. Remove only workload-owned VM, NIC and disks, in dependency order. The VM detaches disks and NIC, so review their retention and charges explicitly. Remove dedicated registration and workload resources only after checking the scope and any diagnostic lock or vault retention requirement. The compute and registration groups are provisioned in the spoke deployment, but are distinct from `NETWORK_RG`.
4. Repeat the network readback and compare IDs and structural settings. Expect workload-specific endpoint records and scoped AMPLS links to disappear only where explicitly removed. The VNet and two subnets, their NSGs and UDR, the vWAN connection, central DNS links, shared Bastion and AMPLS must still exist. Confirm resolver and firewall access from a retained probe. Compilation shows ownership boundaries. This before-and-after comparison proves teardown isolation in the target environment.

For example, run this read-only projection into your protected evidence directory before and after workload removal. Sort object keys and subnet names so an ordering change does not masquerade as a policy change. Compare the other shared resource IDs and rule bodies separately.

```bash
spoke_snapshot() {
  az network vnet subnet list --subscription "$EDGE_SUB" --resource-group "$NETWORK_RG" \
    --vnet-name "$VNET" \
    --query 'sort_by([].{name:name,id:id,defaultOutboundAccess:defaultOutboundAccess,privateEndpointNetworkPolicies:privateEndpointNetworkPolicies,nsg:networkSecurityGroup.id,route:routeTable.id}, &name)' \
    --output json
}
( set -o pipefail; spoke_snapshot | jq -S . > "$PARAM_DIR/spoke-before.json" )
# After approved workload teardown:
( set -o pipefail; spoke_snapshot | jq -S . > "$PARAM_DIR/spoke-after.json" )
diff -u "$PARAM_DIR/spoke-before.json" "$PARAM_DIR/spoke-after.json"
```
