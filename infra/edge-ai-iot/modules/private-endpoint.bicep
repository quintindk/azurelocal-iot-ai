// edge owns its service endpoints. Shared subnet, NSG, routing and DNS remain external.
targetScope = 'resourceGroup'

param name string
param location string
param tags object
param subnetResourceId string
param targetResourceId string

@allowed(['vault', 'iotHub'])
param groupId string
param privateDnsZoneResourceIds array

resource endpoint 'Microsoft.Network/privateEndpoints@2024-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    customNetworkInterfaceName: 'nic-${name}'
    subnet: {
      id: subnetResourceId
    }
    privateLinkServiceConnections: [
      {
        name: name
        properties: {
          privateLinkServiceId: targetResourceId
          groupIds: [groupId]
        }
      }
    ]
  }
}

output resourceId string = endpoint.id
// The network owner adds the zone group using the actual approved endpoint/NIC configuration.
// No approval status, private IP or successful DNS resolution is inferred here.
output dnsZoneGroupRequest object = {
  privateEndpointResourceId: endpoint.id
  targetResourceId: targetResourceId
  privateDnsZoneResourceIds: privateDnsZoneResourceIds
  endpointDeploymentOwner: 'edge'
  dnsDeploymentOwner: 'landing-zone'
}
