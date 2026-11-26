// Deploy in the resource group of the existing platform AMPLS.
// Link the AMW default ingestion DCE, not the Azure Monitor workspace itself.
// Private Prometheus query requires a separate AMW prometheusMetrics endpoint.
targetScope = 'resourceGroup'

param privateLinkScopeName string = 'ampls-platform'
param healthWorkspaceResourceId string
param healthDceResourceId string
param containerInsightsWorkspaceResourceId string = ''
param containerInsightsDceResourceId string = ''
@description('AMW default ingestion DCE ID from metrics.defaultIngestionSettings.dataCollectionEndpointResourceId. Never supply the AMW ID.')
param amwMetricsDceResourceId string = ''

resource ampls 'Microsoft.Insights/privateLinkScopes@2021-07-01-preview' existing = {
  name: privateLinkScopeName
}

var resources = filter([
  healthWorkspaceResourceId
  healthDceResourceId
  containerInsightsWorkspaceResourceId
  containerInsightsDceResourceId
  // Accept only an actual DCE resource ID for the optional AMW ingestion link.
  contains(toLower(amwMetricsDceResourceId), '/providers/microsoft.insights/datacollectionendpoints/') ? amwMetricsDceResourceId : ''
], id => !empty(id))

@batchSize(1)
resource scoped 'Microsoft.Insights/privateLinkScopes/scopedResources@2021-07-01-preview' = [for id in union(resources, []): {
  parent: ampls
  name: 'edge-${uniqueString(toLower(id))}'
  properties: { linkedResourceId: id }
}]
