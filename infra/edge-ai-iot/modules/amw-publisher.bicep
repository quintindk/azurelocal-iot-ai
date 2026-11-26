targetScope = 'resourceGroup'

param dcrName string
param principalId string

var publisherRole = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '3913510d-42f4-4e42-8a64-420c390055eb')
resource dcr 'Microsoft.Insights/dataCollectionRules@2023-03-11' existing = {
  name: dcrName
}
resource publish 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: dcr
  name: guid(dcr.id, principalId, publisherRole)
  properties: {roleDefinitionId: publisherRole, principalId: principalId, principalType: 'ServicePrincipal'}
}
