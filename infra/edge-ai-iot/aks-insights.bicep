targetScope = 'resourceGroup'

param clusterName string
param namePrefix string = 'edge-aks'
param location string = 'westeurope'
param enableContainerInsights bool = true
param deployExtension bool = false
@minValue(1)
@maxValue(5)
param dailyQuotaGb int = 1
// An exact reviewed version is required by the offline activation gate.
param extensionVersion string = ''

var namespaces = ['kube-system', 'azure-arc', 'cert-manager', 'arcnetworking', 'edge-observability']
var namespaceList = '\'${join(namespaces, '\',\'')}\''
var streams = ['Microsoft-Perf', 'Microsoft-InsightsMetrics', 'Microsoft-KubeNodeInventory', 'Microsoft-KubePVInventory']
// Shared with the pre- and post-activation readback checks.
var transforms = loadJsonContent('insights-transforms.json')
var settings = {
  interval: '1m'
  enableContainerLogV2: false
  namespaceFilteringMode: 'Include'
  namespaces: namespaces
  streams: streams
}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = if (enableContainerInsights) {
  name: 'law-${namePrefix}'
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
resource config 'Microsoft.Insights/dataCollectionEndpoints@2023-03-11' = if (enableContainerInsights) {
  name: 'dce-${namePrefix}-config'
  location: location
  properties: {networkAcls: {publicNetworkAccess: 'Disabled'}}
}
resource rule 'Microsoft.Insights/dataCollectionRules@2023-03-11' = if (enableContainerInsights) {
  name: 'dcr-${namePrefix}-insights'
  location: location
  kind: 'Linux'
  properties: {
    dataSources: {extensions: [{name: 'ContainerInsightsExtension', extensionName: 'ContainerInsights', streams: streams, extensionSettings: {dataCollectionSettings: settings}}]}
    destinations: {logAnalytics: [{name: 'aks', workspaceResourceId: workspace.id}]}
    dataFlows: [
      // Container Perf fields do not supply a reliable namespace. Retain only node counters.
      {streams: ['Microsoft-Perf'], destinations: ['aks'], transformKql: transforms.Perf}
      {streams: ['Microsoft-InsightsMetrics'], destinations: ['aks'], transformKql: replace(transforms.InsightsMetrics, '{{namespaces}}', namespaceList)}
      // Cluster-scoped node inventory is explicitly accepted by the owner.
      {streams: ['Microsoft-KubeNodeInventory'], destinations: ['aks']}
      {streams: ['Microsoft-KubePVInventory'], destinations: ['aks'], transformKql: replace(transforms.KubePVInventory, '{{namespaces}}', namespaceList)}
    ]
  }
}
resource cluster 'Microsoft.Kubernetes/connectedClusters@2024-01-01' existing = {
  name: clusterName
}
resource configAssociation 'Microsoft.Insights/dataCollectionRuleAssociations@2023-03-11' = if (enableContainerInsights) {
  scope: cluster
  name: 'configurationAccessEndpoint'
  properties: {dataCollectionEndpointId: config.id}
}
resource ruleAssociation 'Microsoft.Insights/dataCollectionRuleAssociations@2023-03-11' = if (enableContainerInsights) {
  scope: cluster
  name: 'edge-aks-insights'
  properties: {dataCollectionRuleId: rule.id}
}
resource extension 'Microsoft.KubernetesConfiguration/extensions@2023-05-01' = if (enableContainerInsights && deployExtension && !empty(extensionVersion)) {
  scope: cluster
  name: 'azuremonitor-containers'
  location: location
  identity: {type: 'SystemAssigned'}
  properties: {
    extensionType: 'Microsoft.AzureMonitor.Containers'
    releaseTrain: 'Stable'
    autoUpgradeMinorVersion: false
    version: extensionVersion
    scope: {cluster: {releaseNamespace: 'kube-system'}}
    configurationSettings: {
      logAnalyticsWorkspaceResourceID: workspace.id
      'amalogs.useAADAuth': 'true'
      'amalogs.scheduleOnTaintedNodes': 'true'
      dataCollectionSettings: string(settings)
    }
    configurationProtectedSettings: {
      'omsagent.secret.key': '<not_used>'
      'omsagent.secret.wsid': workspace!.properties.customerId
      'amalogs.secret.key': '<not_used>'
      'amalogs.secret.wsid': workspace!.properties.customerId
    }
  }
  dependsOn: [configAssociation, ruleAssociation]
}

output workspaceResourceId string = enableContainerInsights ? workspace!.id : ''
output configurationDceResourceId string = enableContainerInsights ? config!.id : ''
