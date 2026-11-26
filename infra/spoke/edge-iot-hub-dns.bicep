// Landing-zone-owned DNS leaf for the existing edge-owned IoT endpoint.
// Do not replay the endpoint, hub, central zones or shared network parents.
targetScope = 'resourceGroup'

param privateEndpointName string
param zoneGroupName string = 'default'
param iotPrivateDnsZoneResourceId string
param serviceBusPrivateDnsZoneResourceId string

resource endpoint 'Microsoft.Network/privateEndpoints@2024-05-01' existing = {
  name: privateEndpointName
}

resource zoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = {
  parent: endpoint
  name: zoneGroupName
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'iot'
        properties: {
          privateDnsZoneId: iotPrivateDnsZoneResourceId
        }
      }
      {
        name: 'servicebus'
        properties: {
          privateDnsZoneId: serviceBusPrivateDnsZoneResourceId
        }
      }
    ]
  }
}

output privateEndpointResourceId string = endpoint.id
output privateDnsZoneGroupResourceId string = zoneGroup.id
output privateDnsZoneResourceIds array = [
  iotPrivateDnsZoneResourceId
  serviceBusPrivateDnsZoneResourceId
]
