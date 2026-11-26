// Create the cluster identity and edge devices, not service deployment settings.
targetScope = 'resourceGroup'

@minLength(1)
@maxLength(15)
param clusterName string
param location string

@minLength(3)
@maxLength(3)
@description('Three distinct, independently verified Arc machine names in this registration group.')
param arcNodeNames string[]

resource nodes 'Microsoft.HybridCompute/machines@2025-01-13' existing = [for nodeName in arcNodeNames: {
  name: nodeName
}]

resource edgeDevices 'Microsoft.AzureStackHCI/edgeDevices@2025-09-15-preview' = [for (_, index) in arcNodeNames: {
  name: 'default'
  scope: nodes[index]
  kind: 'HCI'
  properties: {}
}]

resource cluster 'Microsoft.AzureStackHCI/clusters@2025-09-15-preview' = {
  name: clusterName
  location: location
  identity: { type: 'SystemAssigned' }
  properties: {}
  dependsOn: [edgeDevices]
}

output clusterResourceId string = cluster.id
output clusterPrincipalId string = cluster.identity.principalId
