// Own only the private vault and its audit setting. Safe to preview separately
// when the diagnostic account already exists and has been verified.
targetScope = 'resourceGroup'

param location string
param vaultName string
param diagnosticStorageId string
param tags object = {}

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: vaultName
  location: location
  tags: tags
  properties: {
    tenantId: subscription().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 90
    enablePurgeProtection: true
    // ARM writes secret child resources. It does not fetch template parameter
    // values from this vault. Enabling the latter would require AzureServices bypass.
    enabledForTemplateDeployment: false
    publicNetworkAccess: 'Disabled'
    networkAcls: { defaultAction: 'Deny', bypass: 'None' }
    accessPolicies: []
  }
}

resource vaultAudit 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'localbox-vault-audit'
  scope: vault
  properties: {
    storageAccountId: diagnosticStorageId
    logs: [{ category: 'AuditEvent', enabled: true }]
  }
}

output keyVaultId string = vault.id
