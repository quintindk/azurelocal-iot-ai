// Central DNS team stage: add only the missing IoT zone and its resolver link.
// Never replay the full DNS VNet/hub deployment just to extend the catalogue.
targetScope = 'resourceGroup'

param resolverVnetResourceId string
param tags object = {
  purpose: 'governed-edge'
}

module zone 'br/public:avm/res/network/private-dns-zone:0.8.1' = {
  name: 'deploy-central-iot-private-dns'
  params: {
    name: 'privatelink.azure-devices.net'
    tags: tags
    virtualNetworkLinks: [
      {
        virtualNetworkResourceId: resolverVnetResourceId
        registrationEnabled: false
      }
    ]
  }
}

output privateDnsZoneResourceId string = zone.outputs.resourceId
