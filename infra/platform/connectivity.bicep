targetScope = 'resourceGroup'

param sourcePrefixes string[] = ['10.200.16.0/24']
param dnsResolverAddresses string[] = ['10.200.8.4']
@minLength(1)
@description('Approved HTTP(S) destinations. Extend this list after dependency review.')
#disable-next-line no-hardcoded-env-urls // Public Azure service allowlist. Override for the target cloud.
param approvedWebFqdns string[] = ['login.microsoftonline.com', 'management.azure.com', '*.his.arc.azure.com', '*.guestconfiguration.azure.com', '*.arc.azure.net', '*.dp.kubernetesconfiguration.azure.com', 'mcr.microsoft.com', '*.data.mcr.microsoft.com', 'windowsupdate.microsoft.com', '*.windowsupdate.microsoft.com']

// ---------------------------------------------------------------------------
// Parameters
// ---------------------------------------------------------------------------

@description('Azure region for all connectivity resources in this region.')
param location string

@description('Resource ID of the pre-created global Virtual WAN (from vwan.bicep). Hardcoded in each region .bicepparam.')
param virtualWanResourceId string

@description('Name of the Virtual Hub for this region (e.g. vhub-platform-san-1 / vhub-test-sec-1).')
param vhubName string

@description('Address prefix for the Virtual Hub (a /23 per region).')
param vhubAddressPrefix string

@description('Hub routing preference.')
@allowed([
  'ExpressRoute'
  'VpnGateway'
  'ASPath'
])
param hubRoutingPreference string = 'ExpressRoute'

@description('Deploy a hub Azure Firewall + policy + Internet routing intent. Set false for a firewall-LESS hub (cost saving): the hub still attaches to the vWAN, but Internet egress is not inspected here - its spokes UDR 0/0 to another region\'s firewall over the backbone. When false the firewall params below are ignored.')
param deployFirewall bool = true

@description('Name of the hub Azure Firewall. Ignored when deployFirewall = false.')
param firewallName string = ''

@description('Name of the Azure Firewall Policy. Ignored when deployFirewall = false.')
param firewallPolicyName string = ''

@description('SKU tier shared by the firewall and its policy.')
@allowed([
  'Standard'
  'Premium'
  'Basic'
])
param firewallTier string = 'Standard'

@description('Number of public IP addresses auto-allocated for the hub firewall.')
@minValue(1)
@maxValue(100)
param firewallPublicIpCount int = 1

@description('Availability zones for the hub firewall. An empty list omits zone redundancy. Choose supported zones before first deployment.')
param firewallAvailabilityZones int[] = []

@description('Threat intelligence mode for the firewall policy.')
@allowed([
  'Alert'
  'Deny'
  'Off'
])
param threatIntelMode string = 'Deny'

@description('Existing common Log Analytics workspace resource ID. Empty disables firewall diagnostic settings.')
param logAnalyticsWorkspaceResourceId string = ''

@description('Tags applied to every resource.')
param tags object = {
  purpose: 'governed-edge'
}

// ---------------------------------------------------------------------------
// Secured-hub stack for this region (hub + policy + firewall + routing intent)
// ---------------------------------------------------------------------------

module securedHub 'modules/secured-hub.bicep' = {
  name: 'deploy-secured-hub-${vhubName}'
  params: {
    location: location
    sourcePrefixes: sourcePrefixes
    dnsResolverAddresses: dnsResolverAddresses
    approvedWebFqdns: approvedWebFqdns
    virtualWanResourceId: virtualWanResourceId
    vhubName: vhubName
    vhubAddressPrefix: vhubAddressPrefix
    hubRoutingPreference: hubRoutingPreference
    deployFirewall: deployFirewall
    firewallName: firewallName
    firewallPolicyName: firewallPolicyName
    firewallTier: firewallTier
    firewallPublicIpCount: firewallPublicIpCount
    firewallAvailabilityZones: firewallAvailabilityZones
    threatIntelMode: threatIntelMode
    logAnalyticsWorkspaceResourceId: logAnalyticsWorkspaceResourceId
    tags: tags
  }
}

// ---------------------------------------------------------------------------
// Outputs (feed the landing-zone vnet module / spoke route tables)
// ---------------------------------------------------------------------------

output virtualWanResourceId string = virtualWanResourceId
output virtualHubResourceId string = securedHub.outputs.virtualHubResourceId
output virtualHubName string = securedHub.outputs.virtualHubName
output connectivityResourceGroupName string = resourceGroup().name
output firewallResourceId string = securedHub.outputs.firewallResourceId
output firewallPrivateIp string = securedHub.outputs.firewallPrivateIp
