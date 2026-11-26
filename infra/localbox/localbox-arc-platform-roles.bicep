// Approved role effects only. Exact independently inspected node/RP identities.
targetScope = 'resourceGroup'

@description('Azure Local resource provider service principal object ID in the deployment tenant.')
param resourceProviderPrincipalId string
@minLength(1)
@description('Arc resource identity principal IDs from independently inspected node readback.')
param nodePrincipalIds string[]
param vaultName string

var manager = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'f5819b54-e033-4d82-ac66-4fec3cbf3f4c')
var device = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '865ae368-6a45-4bd1-8fbf-0d5151f56fc1')
var infra = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'c99c945f-8bd1-4fb1-a903-01460aae6068')
var secrets = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4633458b-17de-408a-b874-0445c86b69e6')
var nodes = union(nodePrincipalIds, [])
var rgBindings = concat(
  [{ principal: resourceProviderPrincipalId, role: manager }],
  map(nodes, node => { principal: node, role: device }),
  map(nodes, node => { principal: node, role: infra })
)

resource rgRoles 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for binding in rgBindings: {
  name: guid(resourceGroup().id, binding.principal, binding.role)
  properties: {
    principalId: binding.principal
    principalType: 'ServicePrincipal'
    roleDefinitionId: binding.role
    description: 'Owner-approved Azure Local platform prerequisite, dedicated RG only.'
  }
}]

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: vaultName
}

resource vaultRoles 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for node in nodes: {
  name: guid(vault.id, node, secrets)
  scope: vault
  properties: {
    principalId: node
    principalType: 'ServicePrincipal'
    roleDefinitionId: secrets
    description: 'Owner-approved Azure Local node secret read, dedicated vault only.'
  }
}]
