// Landing-zone-owned DNS integration for the existing edge-owned endpoint.
// Raw ARM leaf exception: do not replay the workload PE or central zone parents.
targetScope = 'resourceGroup'

param privateEndpointName string
param zoneGroupName string = 'default'
param privateDnsZoneResourceId string

resource endpoint 'Microsoft.Network/privateEndpoints@2024-05-01' existing = {
  name: privateEndpointName
}

resource zoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = {
  parent: endpoint
  name: zoneGroupName
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'vault'
        properties: {
          privateDnsZoneId: privateDnsZoneResourceId
        }
      }
    ]
  }
}

output privateEndpointResourceId string = endpoint.id
output privateDnsZoneGroupResourceId string = zoneGroup.id
output privateDnsZoneResourceId string = privateDnsZoneResourceId
