targetScope = 'subscription'

// ---------------------------------------------------------------------------
// Spoke parameters
// ---------------------------------------------------------------------------

@description('Azure region for the DNS services spoke.')
param location string = 'southafricanorth'

@description('Name of the DNS services resource group.')
param resourceGroupName string = 'rg-dns-san-1'

@description('Name of the DNS services spoke virtual network.')
param vnetName string = 'vnet-dns-san-1'

@description('Address space for the DNS services spoke vnet.')
param vnetAddressPrefixes string[] = [
  '10.200.8.0/22'
]

@description('Name of the DNS Private Resolver inbound subnet (delegated to Microsoft.Network/dnsResolvers).')
param inboundSubnetName string = 'snet-dns-inbound'

@description('Address prefix for the resolver inbound subnet (a /28 is sufficient).')
param inboundSubnetPrefix string = '10.200.8.0/28'

@description('Dedicated subnet for the shared Azure Monitor private endpoint. AMPLS requires at least /27.')
param monitorPrivateEndpointSubnetName string = 'snet-monitor-pe'
param monitorPrivateEndpointSubnetPrefix string = '10.200.9.0/27'

@description('Name of the Azure DNS Private Resolver.')
param dnsResolverName string = 'dnspr-san-1'

@description('Name of the resolver inbound endpoint.')
param inboundEndpointName string = 'inbound-endpoint'

@description('STATIC private IP for the resolver inbound endpoint. Must sit inside inboundSubnetPrefix and is hardcoded by spokes / the P2S gateway as their DNS server.')
param resolverInboundIp string = '10.200.8.4'

// ---------------------------------------------------------------------------
// Private DNS zone catalogue
// ---------------------------------------------------------------------------

@description('Catalogue of private DNS zones to host centrally. Add a service = add a zone name. Each is linked to the DNS spoke vnet (so the resolver answers it) plus any additionalLinkedVnetResourceIds.')
param privateDnsZones string[] = [
  // Key Vault and Redis.
  'privatelink.vaultcore.azure.net'
  'privatelink.redis.cache.windows.net'
  'privatelink.redis.azure.net'
  // Common services (future expansion)
  'privatelink.blob.${environment().suffixes.storage}'
  'privatelink.file.${environment().suffixes.storage}'
  'privatelink.queue.${environment().suffixes.storage}'
  'privatelink.table.${environment().suffixes.storage}'
  'privatelink.dfs.${environment().suffixes.storage}'
  #disable-next-line no-hardcoded-env-urls
  'privatelink.database.windows.net'
  'privatelink.documents.azure.com'
  'privatelink.azurecr.io'
  'privatelink.azure-devices.net'
  'privatelink.servicebus.windows.net'
  'privatelink.${location}.azmk8s.io'
  // AI services and search.
  #disable-next-line no-hardcoded-env-urls
  'privatelink.services.ai.azure.com'
  #disable-next-line no-hardcoded-env-urls
  'privatelink.openai.azure.com'
  #disable-next-line no-hardcoded-env-urls
  'privatelink.cognitiveservices.azure.com'
  'privatelink.search.windows.net'
  // Azure Monitor private link (AMPLS).
  'privatelink.monitor.azure.com'
  'privatelink.oms.opinsights.azure.com'
  'privatelink.ods.opinsights.azure.com'
  'privatelink.agentsvc.azure-automation.net'
]

@description('Additional approved consumer vnet resource IDs to link every catalogue zone to. Cross-subscription links are supported.')
param additionalLinkedVnetResourceIds string[] = []

@description('Tags applied to every resource.')
param tags object = {
  purpose: 'governed-edge'
}

// ---------------------------------------------------------------------------
// Hub wiring (connectivity.bicep outputs)
// ---------------------------------------------------------------------------

@description('Subscription ID of the connectivity subscription hosting the hub.')
param hubSubscriptionId string

@description('Resource group of the Virtual WAN hub.')
param hubResourceGroupName string = 'rg-connectivity-san-1'

@description('Name of the Virtual WAN hub. Output virtualHubName of connectivity.bicep.')
param hubName string = 'vhub-platform-san-1'

@description('Name of the hub<->spoke connection. Keep stable: identity of the connection on the hub.')
param hubConnectionName string = 'peer-to-vnet-dns-san-1'

// ---------------------------------------------------------------------------
// DNS services spoke (vended via the landing-zone module)
// -----------------------------------------------------------------------------
// No NSG / no route table: the resolver only forwards to Azure-provided DNS
// (168.63.129.16) and answers the linked zones, so it needs no egress UDR. The
// inbound subnet is delegated to Microsoft.Network/dnsResolvers. dnsServers is []
// so this vnet uses Azure DNS and never points at its own resolver (bootstrap).
// ---------------------------------------------------------------------------

module landingZone 'modules/landing-zone-vnet.bicep' = {
  name: 'deploy-dns-landing-zone'
  params: {
    location: location
    resourceGroupName: resourceGroupName
    vnetName: vnetName
    vnetAddressPrefixes: vnetAddressPrefixes
    tags: tags
    dnsServers: []
    subnets: [
      {
        name: inboundSubnetName
        addressPrefix: inboundSubnetPrefix
        delegation: 'Microsoft.Network/dnsResolvers'
        defaultOutboundAccess: false
      }
      {
        name: monitorPrivateEndpointSubnetName
        addressPrefix: monitorPrivateEndpointSubnetPrefix
        privateEndpointNetworkPolicies: 'Disabled'
        defaultOutboundAccess: false
      }
    ]
    hubSubscriptionId: hubSubscriptionId
    hubResourceGroupName: hubResourceGroupName
    hubName: hubName
    hubConnectionName: hubConnectionName
  }
}

// ---------------------------------------------------------------------------
// Azure DNS Private Resolver (AVM) with a static-IP inbound endpoint
// ---------------------------------------------------------------------------

module dnsResolver 'br/public:avm/res/network/dns-resolver:0.5.7' = {
  name: 'deploy-dns-resolver'
  scope: resourceGroup(resourceGroupName)
  params: {
    name: dnsResolverName
    location: location
    tags: tags
    virtualNetworkResourceId: landingZone.outputs.vnetResourceId
    inboundEndpoints: [
      {
        name: inboundEndpointName
        subnetResourceId: landingZone.outputs.subnetResourceIds[0]
        privateIpAddress: resolverInboundIp
        privateIpAllocationMethod: 'Static'
      }
    ]
  }
}

// ---------------------------------------------------------------------------
// Private DNS zone catalogue (AVM), each linked to the resolver vnet (+ extras)
// -----------------------------------------------------------------------------
// The link to the resolver vnet is REQUIRED: the resolver only answers a
// privatelink zone that is linked to its own vnet. registrationEnabled is false
// (these are private-link zones; PEs write their own A records via the PE's
// privateDnsZoneGroup).
// ---------------------------------------------------------------------------

var extraVnetLinks = [
  for vnetId in additionalLinkedVnetResourceIds: {
    virtualNetworkResourceId: vnetId
    registrationEnabled: false
  }
]

module privateDnsZone 'br/public:avm/res/network/private-dns-zone:0.8.1' = [
  for zone in privateDnsZones: {
    name: 'deploy-pdnsz-${uniqueString(zone)}'
    scope: resourceGroup(resourceGroupName)
    params: {
      name: zone
      tags: tags
      virtualNetworkLinks: concat(
        [
          {
            virtualNetworkResourceId: landingZone.outputs.vnetResourceId
            registrationEnabled: false
          }
        ],
        extraVnetLinks
      )
    }
  }
]

// ---------------------------------------------------------------------------
// Outputs (feed spoke dnsServers, the P2S gateway customDnsServers, and the
// consumer zone-id distribution script)
// ---------------------------------------------------------------------------

output resourceGroupName string = resourceGroupName
output dnsServicesVnetResourceId string = landingZone.outputs.vnetResourceId
output resolverInboundIp string = resolverInboundIp
output monitorPrivateEndpointSubnetResourceId string = resourceId(subscription().subscriptionId, resourceGroupName, 'Microsoft.Network/virtualNetworks/subnets', vnetName, monitorPrivateEndpointSubnetName)
output privateDnsZoneNames string[] = privateDnsZones
output privateDnsZoneResourceIds string[] = [
  for (zone, i) in privateDnsZones: privateDnsZone[i].outputs.resourceId
]
