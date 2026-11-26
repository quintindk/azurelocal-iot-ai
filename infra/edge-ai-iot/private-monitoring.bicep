targetScope = 'resourceGroup'

param location string = 'southafricanorth'
param arcOidcIssuer string
@maxLength(24)
param namePrefix string = 'edge'
param healthPublisherSubject string = 'system:serviceaccount:edge-observability:health-publisher'
@minValue(1)
@maxValue(5)
param dailyQuotaGb int = 1
param enableManagedPrometheus bool = false
@description('For the second pass, supply the workspace default DCR ID read from metrics.defaultIngestionSettings.dataCollectionRuleResourceId.')
param amwDefaultDcrResourceId string = ''
param prometheusPublisherSubject string = 'system:serviceaccount:edge-observability:prometheus'
var publisherRole = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '3913510d-42f4-4e42-8a64-420c390055eb')

resource healthLogs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: '${namePrefix}-law-infra-health'
  location: location
  properties: {
    sku: {name: 'PerGB2018'}
    retentionInDays: 30
    workspaceCapping: {dailyQuotaGb: dailyQuotaGb}
    publicNetworkAccessForIngestion: 'Disabled'
    publicNetworkAccessForQuery: 'Disabled'
    features: {enableLogAccessUsingOnlyResourcePermissions: false}
  }
}
var columns = [
  {name: 'TimeGenerated', type: 'datetime'}
  {name: 'Component', type: 'string'}
  {name: 'Availability', type: 'string'}
  {name: 'CpuPressurePercent', type: 'real'}
  {name: 'MemoryPressurePercent', type: 'real'}
  {name: 'StoragePressurePercent', type: 'real'}
  {name: 'DeployedVersion', type: 'string'}
  {name: 'DeploymentStatus', type: 'string'}
]
resource healthTable 'Microsoft.OperationalInsights/workspaces/tables@2022-10-01' = {
  parent: healthLogs
  name: 'EdgeInfrastructureHealth_CL'
  properties: {
    schema: {name: 'EdgeInfrastructureHealth_CL', columns: columns}
    plan: 'Analytics'
    retentionInDays: 30
    totalRetentionInDays: 30
  }
}
resource healthDce 'Microsoft.Insights/dataCollectionEndpoints@2023-03-11' = {
  name: '${namePrefix}-dce-health'
  location: location
  properties: {networkAcls: {publicNetworkAccess: 'Disabled'}}
}
resource healthDcr 'Microsoft.Insights/dataCollectionRules@2023-03-11' = {
  name: '${namePrefix}-dcr-infra-health'
  location: location
  kind: 'Direct'
  properties: {
    dataCollectionEndpointId: healthDce.id
    streamDeclarations: {'Custom-EdgeInfrastructureHealth': {columns: columns}}
    destinations: {logAnalytics: [{name: 'health', workspaceResourceId: healthLogs.id}]}
    dataFlows: [{
      streams: ['Custom-EdgeInfrastructureHealth']
      destinations: ['health']
      transformKql: 'source | project TimeGenerated, Component, Availability, CpuPressurePercent, MemoryPressurePercent, StoragePressurePercent, DeployedVersion, DeploymentStatus'
      outputStream: 'Custom-EdgeInfrastructureHealth_CL'
    }]
  }
  dependsOn: [healthTable]
}
resource healthIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: '${namePrefix}-id-health-publisher'
  location: location
}
resource healthFederation 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2024-11-30' = {
  parent: healthIdentity
  name: 'arc-health-publisher'
  properties: {issuer: arcOidcIssuer, subject: healthPublisherSubject, audiences: ['api://AzureADTokenExchange']}
}
resource healthPublish 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: healthDcr
  name: guid(healthDcr.id, healthIdentity.id, publisherRole)
  properties: {roleDefinitionId: publisherRole, principalId: healthIdentity.properties.principalId, principalType: 'ServicePrincipal'}
}

resource amw 'Microsoft.Monitor/accounts@2023-04-03' = if (enableManagedPrometheus) {
  name: '${namePrefix}-amw'
  location: location
  properties: {publicNetworkAccess: 'Disabled'}
}
resource promIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = if (enableManagedPrometheus) {
  name: '${namePrefix}-id-prom-remotewrite'
  location: location
}
resource promFederation 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2024-11-30' = if (enableManagedPrometheus) {
  parent: promIdentity
  name: 'arc-prometheus'
  properties: {issuer: arcOidcIssuer, subject: prometheusPublisherSubject, audiences: ['api://AzureADTokenExchange']}
}
var defaultDcrParts = split(empty(amwDefaultDcrResourceId) ? '/subscriptions/unused/resourceGroups/unused/providers/Microsoft.Insights/dataCollectionRules/unused' : amwDefaultDcrResourceId, '/')
module promPublish 'modules/amw-publisher.bicep' = if (enableManagedPrometheus && !empty(amwDefaultDcrResourceId)) {
  name: 'edge-prometheus-publisher'
  scope: resourceGroup(defaultDcrParts[2], defaultDcrParts[4])
  params: {dcrName: defaultDcrParts[8], principalId: promIdentity!.properties.principalId}
}

output healthWorkspaceId string = healthLogs.id
output healthDceId string = healthDce.id
output healthDcrId string = healthDcr.id
output healthPublisherClientId string = healthIdentity.properties.clientId
output amwId string = enableManagedPrometheus ? amw!.id : ''
output prometheusClientId string = enableManagedPrometheus ? promIdentity!.properties.clientId : ''
