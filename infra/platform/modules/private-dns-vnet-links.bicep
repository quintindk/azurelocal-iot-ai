// Link consumers to existing central zones without recreating those zones.
// Raw ARM exception: the AVM zone module owns the zone and cannot be used here
// just to manage links without taking ownership of its existing configuration.
targetScope = 'resourceGroup'

@description('Names of existing zones in the central DNS resource group.')
param zoneNames string[]

@description('Resource ID of an existing consumer VNet.')
param vnetResourceId string

@description('Tags for the links.')
param tags object = {}

resource links 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [for zone in zoneNames: {
  name: '${zone}/link-${last(split(vnetResourceId, '/'))}'
  location: 'global'
  tags: tags
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnetResourceId
    }
  }
}]

output resourceIds array = [for (zone, i) in zoneNames: links[i].id]
