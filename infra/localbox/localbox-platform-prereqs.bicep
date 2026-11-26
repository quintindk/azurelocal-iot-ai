// Owned private prerequisites for the three-node No Witness path.
// No nodes, cluster, role assignments, secrets or shared networking.
targetScope = 'resourceGroup'

param azureLocalInstanceLocation string
param diagnosticStorageName string
param vaultName string
param tags object = {}

resource diagnostic 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: diagnosticStorageName
  location: azureLocalInstanceLocation
  tags: tags
  kind: 'StorageV2'
  sku: { name: 'Standard_LRS' }
  properties: {
    accessTier: 'Hot'
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    supportsHttpsTrafficOnly: true
    minimumTlsVersion: 'TLS1_2'
    publicNetworkAccess: 'Disabled'
    networkAcls: { defaultAction: 'Deny', bypass: 'AzureServices' }
  }
}

resource diagnosticRetention 'Microsoft.Storage/storageAccounts/managementPolicies@2023-05-01' = {
  parent: diagnostic
  name: 'default'
  properties: {
    policy: {
      rules: [{
        name: 'localbox-vault-audit-90-days'
        enabled: true
        type: 'Lifecycle'
        definition: {
          filters: {
            blobTypes: ['appendBlob', 'blockBlob']
            prefixMatch: ['insights-logs-auditevent/']
          }
          actions: {
            baseBlob: { delete: { daysAfterModificationGreaterThan: 90 } }
          }
        }
      }]
    }
  }
}

resource diagnosticLock 'Microsoft.Authorization/locks@2020-05-01' = {
  name: 'localbox-diagnostics-retain'
  scope: diagnostic
  properties: { level: 'CanNotDelete', notes: 'Keep diagnostics until the operator explicitly removes the lock.' }
}

module deploymentVault 'modules/deployment-vault.bicep' = {
  name: 'localbox-deployment-vault-${vaultName}'
  params: {
    location: azureLocalInstanceLocation
    vaultName: vaultName
    diagnosticStorageId: diagnostic.id
    tags: tags
  }
}

output keyVaultId string = deploymentVault.outputs.keyVaultId
output diagnosticStorageId string = diagnostic.id
