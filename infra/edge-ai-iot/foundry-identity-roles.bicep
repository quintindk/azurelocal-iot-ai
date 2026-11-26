targetScope = 'resourceGroup'

param clusterName string
@description('Actual Arc cluster identity from independent readback, never a human/worker identity.')
param arcPrincipalId string
@description('Actual installed inference-operator identity from independent readback.')
param foundryPrincipalId string

resource arc 'Microsoft.Kubernetes/connectedClusters@2024-07-01-preview' existing = {
  name: clusterName
}

var inferenceRoleId = '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'
var readerRoleId = 'acdd72a7-3385-48ef-bd42-f606fba81ae7'

resource arcAuthReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(arc.id, arcPrincipalId, inferenceRoleId)
  scope: arc
  properties: {
    principalId: arcPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', inferenceRoleId)
  }
}

resource foundryReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(arc.id, foundryPrincipalId, readerRoleId)
  scope: arc
  properties: {
    principalId: foundryPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', readerRoleId)
  }
}

output assignmentIds array = [arcAuthReader.id, foundryReader.id]
