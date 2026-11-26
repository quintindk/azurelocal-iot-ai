// Separate stage after independent cluster identity readback. One vault-only grant.
targetScope = 'resourceGroup'

param vaultName string
@minLength(1)
@description('System-assigned principal ID read from the newly created Azure Local cluster.')
param clusterPrincipalId string

var secretsUser = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6')

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: vaultName
}

resource assignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: vault
  name: guid(vault.id, clusterPrincipalId, secretsUser)
  properties: {
    principalId: clusterPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: secretsUser
  }
}
