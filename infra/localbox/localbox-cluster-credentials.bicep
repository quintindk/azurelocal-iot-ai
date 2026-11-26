// Credential children only. Does not create, change or open the deployment vault.
targetScope = 'resourceGroup'

@minLength(1)
@maxLength(15)
param clusterName string
param vaultName string

@secure()
@minLength(1)
@description('Base64 of UTF-8 username:password for the shared cluster-node local administrator. Treat as a secret.')
param localCredential string

@secure()
@minLength(1)
@description('Base64 of UTF-8 unqualified LCM username:password. Treat as a secret.')
param lcmCredential string

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: vaultName
}

resource localAdmin 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: vault
  name: '${clusterName}-LocalAdminCredential'
  properties: {
    contentType: 'Secret'
    value: localCredential
    attributes: { enabled: true }
  }
}

resource lcmUser 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: vault
  name: '${clusterName}-AzureStackLCMUserCredential'
  properties: {
    contentType: 'Secret'
    value: lcmCredential
    attributes: { enabled: true }
  }
}
