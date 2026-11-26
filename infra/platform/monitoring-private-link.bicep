targetScope = 'resourceGroup'

param location string = 'southafricanorth'
param privateLinkScopeName string = 'ampls-platform'
param privateEndpointName string = 'pe-monitor-san-1'
param dnsResourceGroupName string = 'rg-dns-san-1'
param dnsVnetName string = 'vnet-dns-san-1'
param subnetName string = 'snet-monitor-pe'
param tags object = {
  purpose: 'platform-monitoring'
  environment: 'lab'
}

resource privateLinkScope 'Microsoft.Insights/privateLinkScopes@2021-07-01-preview' existing = {
  name: privateLinkScopeName
}

var zoneNames = [
  'privatelink.monitor.azure.com'
  'privatelink.oms.opinsights.azure.com'
  'privatelink.ods.opinsights.azure.com'
  'privatelink.agentsvc.azure-automation.net'
  'privatelink.blob.${environment().suffixes.storage}'
]

module privateEndpoint 'br/public:avm/res/network/private-endpoint:0.10.1' = {
  name: 'deploy-platform-monitor-endpoint'
  params: {
    name: privateEndpointName
    location: location
    subnetResourceId: resourceId(subscription().subscriptionId, dnsResourceGroupName, 'Microsoft.Network/virtualNetworks/subnets', dnsVnetName, subnetName)
    privateLinkServiceConnections: [
      {
        name: 'platform-monitor'
        properties: {
          privateLinkServiceId: privateLinkScope.id
          groupIds: ['azuremonitor']
        }
      }
    ]
    privateDnsZoneGroup: {
      name: 'platform-monitor'
      privateDnsZoneGroupConfigs: [for zone in zoneNames: {
        name: replace(zone, '.', '-')
        privateDnsZoneResourceId: resourceId(subscription().subscriptionId, dnsResourceGroupName, 'Microsoft.Network/privateDnsZones', zone)
      }]
    }
    tags: tags
  }
}

output privateEndpointResourceId string = privateEndpoint.outputs.resourceId
