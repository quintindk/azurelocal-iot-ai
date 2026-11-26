// Network-owner leaf. Underlying vault/storage/RG are owned by the LocalBox team.
// Default is inert. Pass true only AFTER exact target/readiness and preview gates.
targetScope = 'resourceGroup'

@description('The owner confirmed the exact targets exist and the scoped preview was accepted. Not a substitute for checking those facts.')
param targetResourcesReady bool = false

param spoke object
param privateDnsZoneIds object
@description('Map deploymentVault and diagnosticBlob to the No Witness prerequisite resource IDs.')
param targetResourceIds object = {}
var profile = loadJsonContent('./edge-localbox-platform-network.json')

module privateEndpoints 'br/public:avm/res/network/private-endpoint:0.10.1' = [for target in profile.targets: if (targetResourcesReady) {
  name: 'deploy-${target.privateEndpointName}'
  params: {
    name: target.privateEndpointName
    location: spoke.location
    enableTelemetry: false
    subnetResourceId: spoke.subnets['snet-private-endpoints'].resourceId
    privateLinkServiceConnections: [
      {
        name: target.purpose
        properties: {
          privateLinkServiceId: targetResourceIds[target.key]
          groupIds: [target.groupId]
        }
      }
    ]
    privateDnsZoneGroup: {
      name: 'default'
      privateDnsZoneGroupConfigs: [
        {
          name: target.groupId
          privateDnsZoneResourceId: privateDnsZoneIds[target.dnsKey]
        }
      ]
    }
    tags: {
      project: 'azurelocalbox'
      environment: 'lab'
      purpose: target.purpose
    }
  }
}]

output plannedPrivateEndpointNames array = [for target in profile.targets: target.privateEndpointName]
output applyGateAcknowledged bool = targetResourcesReady
output trafficVerified bool = false
output platformReadinessVerified bool = false
