targetScope = 'subscription'

@description('Region for the monitoring resource group and workspace.')
param location string = 'southafricanorth'

@description('Dedicated resource group for platform monitoring.')
param resourceGroupName string = 'rg-monitor-san-1'

@description('Common workspace consumed by platform diagnostics.')
param workspaceName string = 'law-platform-san-1'

@minValue(30)
@maxValue(730)
@description('Default retention in days. Table-level settings can override this.')
param retentionInDays int = 30

@minValue(-1)
@description('Ingestion threshold in GB/day. -1 disables it. Not a guaranteed spend cap.')
param dailyQuotaGb int = 2

@description('Shared AMPLS for the single connected DNS environment.')
param privateLinkScopeName string = 'ampls-platform'

@description('Platform ownership tags.')
param tags object = {
  purpose: 'platform-monitoring'
  environment: 'lab'
}

module monitoringGroup 'br/public:avm/res/resources/resource-group:0.4.3' = {
  name: 'deploy-platform-monitoring-rg'
  params: {
    name: resourceGroupName
    location: location
    tags: tags
  }
}

module workspace 'br/public:avm/res/operational-insights/workspace:0.9.1' = {
  name: 'deploy-platform-workspace'
  scope: resourceGroup(resourceGroupName)
  params: {
    name: workspaceName
    location: location
    skuName: 'PerGB2018'
    dataRetention: retentionInDays
    dailyQuotaGb: dailyQuotaGb
    publicNetworkAccessForIngestion: 'Disabled'
    publicNetworkAccessForQuery: 'Disabled'
    // No customer-managed query storage is provisioned by this entry point.
    forceCmkForQuery: false
    tags: tags
  }
  dependsOn: [monitoringGroup]
}

output workspaceResourceId string = workspace.outputs.resourceId
output workspaceName string = workspace.outputs.name
output workspaceResourceGroupName string = resourceGroupName
output workspaceSubscriptionId string = subscription().subscriptionId
output workspaceId string = workspace.outputs.logAnalyticsWorkspaceId

// Create the scope early with the workspace. Its endpoint is a separate stage
// after central DNS exists, avoiding monitoring -> DNS -> hub -> monitoring cycles.
module privateLinkScope 'br/public:avm/res/insights/private-link-scope:0.7.3' = {
  name: 'deploy-platform-monitor-scope'
  scope: resourceGroup(resourceGroupName)
  params: {
    name: privateLinkScopeName
    accessModeSettings: {
      ingestionAccessMode: 'PrivateOnly'
      queryAccessMode: 'PrivateOnly'
    }
    scopedResources: [
      {
        name: 'platform-workspace'
        linkedResourceId: workspace.outputs.resourceId
      }
    ]
    tags: tags
  }
}

output privateLinkScopeResourceId string = privateLinkScope.outputs.resourceId
