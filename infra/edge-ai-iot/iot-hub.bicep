// Each publisher must restrict fleet twin/health fields to its approved schema.
// The hub does not enforce the application payload allowlist or provision device identities.
targetScope = 'resourceGroup'

param location string
param name string
param tags object = {}
param privateEndpointSubnetResourceId string
param iotHubPrivateDnsZoneResourceId string
param serviceBusPrivateDnsZoneResourceId string

@description('IoT Hub S1 units. Size against measured fleet traffic.')
@minValue(1)
param capacity int = 1

resource hub 'Microsoft.Devices/IotHubs@2023-06-30' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: 'S1'
    capacity: capacity
  }
  properties: {
    publicNetworkAccess: 'Disabled'
    disableLocalAuth: true
    networkRuleSets: {
      defaultAction: 'Deny'
      applyToBuiltInEventHubEndpoint: true
      ipRules: []
    }
  }
}

output iotHubResourceId string = hub.id
output iotHubHostName string = hub.properties.hostName
module hubEndpoint './modules/private-endpoint.bicep' = {
  name: 'edge-iot-endpoint'
  params: {
    name: 'pe-${name}'
    location: location
    tags: tags
    subnetResourceId: privateEndpointSubnetResourceId
    targetResourceId: hub.id
    groupId: 'iotHub'
    privateDnsZoneResourceIds: [iotHubPrivateDnsZoneResourceId, serviceBusPrivateDnsZoneResourceId]
  }
}

output iotHubPrivateEndpointResourceId string = hubEndpoint.outputs.resourceId
output dnsZoneGroupRequest object = hubEndpoint.outputs.dnsZoneGroupRequest
