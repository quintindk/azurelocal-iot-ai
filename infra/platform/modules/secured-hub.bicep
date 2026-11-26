// =============================================================================
// Secured hub: reusable per-region secured-hub stack (AVM-based)
// -----------------------------------------------------------------------------
// Vends ONE regional secured hub into the (single, global) Virtual WAN:
//   * Virtual Hub attached to the pre-created global vWAN (by resource ID)
//   * Firewall Policy (+ one shared common-port egress rule collection group)
//   * Azure Firewall in vWAN hub mode (AZFW_Hub), attached to the hub
//   * inline routing intent (InternetTraffic -> firewall; PrivateTraffic left None)
//
// Deployed at RESOURCE GROUP scope (the region's connectivity RG). The routing
// intent is an inline resourceGroup-scoped child of the hub, referencing the
// firewall as its next hop - declaring it as a SIBLING (not a hub-module
// property) keeps it a leaf and avoids the hub<->firewall cycle (firewall needs
// the hub id; routing intent needs the firewall id). Keeping this a
// resourceGroup-scoped module is exactly why the caller (connectivity.bicep)
// can stay resourceGroup-scoped rather than being forced to subscription scope
// per BCP165.
//
// The vWAN itself is NOT created here - it is a single global resource created
// once by vwan.bicep and referenced by every regional hub via virtualWanResourceId.
//
// PrivateTraffic is intentionally NOT routed through the firewall: forcing
// RFC1918 through AZFW broke cross-spoke + Bastion paths and had to be reverted.
// Do NOT add a PrivateTraffic policy without re-validating Bastion and
// spoke-to-spoke connectivity across every hub.
// =============================================================================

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

@description('Azure region for this hub and its firewall/policy.')
param location string

@description('Resource ID of the pre-created global Virtual WAN (output of vwan.bicep).')
param virtualWanResourceId string

@description('Name of the Virtual Hub.')
param vhubName string

@description('Address prefix for the Virtual Hub (a /23 in the live deployment).')
param vhubAddressPrefix string

@description('Hub routing preference.')
@allowed([
  'ExpressRoute'
  'VpnGateway'
  'ASPath'
])
param hubRoutingPreference string = 'ExpressRoute'

@description('Deploy a hub Azure Firewall + policy + Internet routing intent for this hub. Set false for a firewall-LESS hub (e.g. to save cost): the hub still attaches to the vWAN and provides native routing, but Internet egress is NOT inspected here - spokes must UDR their 0/0 to another region\'s firewall (cross-region over the backbone) or egress direct. When false, firewallName/firewallPolicyName and the other firewall params are ignored.')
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

@description('Availability zones for the hub firewall. Empty = zone-redundancy disabled; zones cannot be changed after creation.')
param firewallAvailabilityZones int[] = []

@description('Threat intelligence mode for the firewall policy.')
@allowed([
  'Alert'
  'Deny'
  'Off'
])
param threatIntelMode string = 'Deny'

@description('Tags applied to every resource.')
param tags object = {}

@description('Existing common workspace for explicit firewall log categories. Empty disables diagnostic settings.')
param logAnalyticsWorkspaceResourceId string = ''

// ---------------------------------------------------------------------------
// Virtual Hub (AVM)
// Firewall is attached from the firewall module (firewall.virtualHubResourceId),
// so azureFirewallResourceId is intentionally NOT set here (avoids the cycle).
// The hub is then secured with the inline routing-intent resource below.
// ---------------------------------------------------------------------------

module vhub 'br/public:avm/res/network/virtual-hub:0.5.0' = {
  name: 'deploy-vhub-${vhubName}'
  params: {
    name: vhubName
    location: location
    addressPrefix: vhubAddressPrefix
    virtualWanResourceId: virtualWanResourceId
    sku: 'Standard'
    hubRoutingPreference: hubRoutingPreference
    tags: tags
  }
}

// ---------------------------------------------------------------------------
// Firewall Policy (AVM) + separately owned shared rule collection group
// -----------------------------------------------------------------------------
// Common HTTP/S uses application rules. PrivateTraffic stays on native hub
// routing and retains its existing NSGs. Never recreate the public catch-all.
// ---------------------------------------------------------------------------

module firewallPolicy 'br/public:avm/res/network/firewall-policy:0.3.5' = if (deployFirewall) {
  name: 'deploy-fwpolicy-${firewallPolicyName}'
  params: {
    name: firewallPolicyName
    location: location
    tier: firewallTier
    threatIntelMode: threatIntelMode
    enableProxy: true
    tags: tags
  }
}

module standardEgress '../network/standard-egress-rules.bicep' = if (deployFirewall) {
  name: 'deploy-standard-shared-egress-rules'
  params: {
    firewallPolicyName: firewallPolicyName
    sourcePrefixes: sourcePrefixes
    dnsResolverAddresses: dnsResolverAddresses
    approvedWebFqdns: approvedWebFqdns
  }
  dependsOn: [firewallPolicy]
}

// ---------------------------------------------------------------------------
// Azure Firewall (AVM) - vWAN hub mode (AZFW_Hub derived from the hub id)
// ---------------------------------------------------------------------------

module firewall 'br/public:avm/res/network/azure-firewall:0.10.1' = if (deployFirewall) {
  name: 'deploy-firewall-${firewallName}'
  params: {
    name: firewallName
    location: location
    azureSkuTier: firewallTier
    virtualHubResourceId: vhub.outputs.resourceId
    firewallPolicyId: firewallPolicy!.outputs.resourceId
    diagnosticSettings: empty(logAnalyticsWorkspaceResourceId) ? [] : [
      {
        name: 'platform-firewall-logs'
        workspaceResourceId: logAnalyticsWorkspaceResourceId
        logAnalyticsDestinationType: 'Dedicated'
        logCategoriesAndGroups: [
          { category: 'AZFWNetworkRule' }
           { category: 'AZFWApplicationRule' }
           { category: 'AZFWThreatIntel' }
        ]
        metricCategories: []
      }
    ]
    availabilityZones: firewallAvailabilityZones
    hubIPAddresses: {
      publicIPs: {
        count: firewallPublicIpCount
      }
    }
    tags: tags
  }
}

// ---------------------------------------------------------------------------
// Hub routing intent (inline, post-firewall).
// -----------------------------------------------------------------------------
// Secures the hub with routing intent (InternetTraffic -> Azure Firewall only).
// Declared as a SIBLING resource whose nextHop references the firewall, NOT as a
// property of the hub module - that keeps it a leaf and avoids the hub<->firewall
// cycle. PrivateTraffic is intentionally left unrouted (None): forcing RFC1918
// through AZFW broke cross-spoke paths, so private flows use native hub routing
// (including cross-region hub-to-hub traffic across the vWAN backbone). Do NOT
// add a PrivateTraffic policy without re-validating Bastion + spoke-to-spoke.
// Spoke connections are NOT created here: each spoke self-registers via
// modules/landing-zone-vnet.bicep, and routing intent auto-applies to them.
// ---------------------------------------------------------------------------

resource hub 'Microsoft.Network/virtualHubs@2024-05-01' existing = {
  name: vhubName
}

resource routingIntent 'Microsoft.Network/virtualHubs/routingIntent@2024-05-01' = if (deployFirewall) {
  parent: hub
  name: 'routingIntent'
  properties: {
    routingPolicies: [
      {
        name: 'InternetTraffic'
        destinations: [
          'Internet'
        ]
        nextHop: firewall!.outputs.resourceId
      }
    ]
  }
}

// ---------------------------------------------------------------------------
// Outputs (feed the landing-zone vnet module / spoke route tables)
// -----------------------------------------------------------------------------
// firewallResourceId / firewallPrivateIp are empty when deployFirewall = false;
// spokes on a firewall-less hub must UDR their 0/0 to another region's firewall.
// ---------------------------------------------------------------------------

output virtualHubResourceId string = vhub.outputs.resourceId
output virtualHubName string = vhubName
output firewallResourceId string = deployFirewall ? firewall!.outputs.resourceId : ''
// AVM's privateIp output reads VNet-mode ipConfigurations and is empty in hub
// mode. Read the hub address in a separate deployment after the firewall exists.
module firewallReadback 'hub-firewall-readback.bicep' = if (deployFirewall) {
  name: 'readback-firewall-${firewallName}'
  params: {
    firewallName: firewall!.outputs.name
  }
}

output firewallPrivateIp string = deployFirewall ? firewallReadback!.outputs.privateIp : ''
