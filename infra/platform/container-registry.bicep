targetScope = 'subscription'

param location string = 'southafricanorth'
param resourceGroupName string = 'rg-registry-san-1'

@minLength(5)
@maxLength(50)
param registryName string

param privateEndpointSubnetResourceId string
param privateDnsZoneResourceId string
param logAnalyticsWorkspaceResourceId string
param tags object = {
  purpose: 'shared-container-registry'
  environment: 'lab'
}

module registryRg 'br/public:avm/res/resources/resource-group:0.4.3' = {
  name: 'deploy-registry-rg-${location}'
  params: {
    name: resourceGroupName
    location: location
    tags: tags
  }
}

module registry 'br/public:avm/res/container-registry/registry:0.13.1' = {
  name: 'deploy-platform-registry-${location}'
  scope: resourceGroup(resourceGroupName)
  params: {
    name: registryName
    location: location
    tags: tags
    acrSku: 'Premium'
    acrAdminUserEnabled: false
    anonymousPullEnabled: false
    publicNetworkAccess: 'Disabled'
    networkRuleBypassOptions: 'None'
    networkRuleBypassAllowedForTasks: false
    networkRuleSetDefaultAction: 'Deny'
    networkRuleSetIpRules: []
    roleAssignmentMode: 'AbacRepositoryPermissions'
    roleAssignments: []
    azureADAuthenticationAsArmPolicyStatus: 'disabled'
    exportPolicyStatus: 'disabled'
    // No automatic deletion of untagged manifests without a lifecycle decision.
    retentionPolicyStatus: 'disabled'
    zoneRedundancy: 'Disabled'
    dataEndpointEnabled: true
    replications: []
    tasks: []
    tokens: []
    privateEndpoints: [
      {
        name: 'pe-registry-san-1'
        location: location
        subnetResourceId: privateEndpointSubnetResourceId
        privateDnsZoneGroup: {
          name: 'platform-registry'
          privateDnsZoneGroupConfigs: [
            {
              name: 'privatelink-azurecr-io'
              privateDnsZoneResourceId: privateDnsZoneResourceId
            }
          ]
        }
      }
    ]
    diagnosticSettings: [
      {
        name: 'platform-registry-audit'
        workspaceResourceId: logAnalyticsWorkspaceResourceId
        logCategoriesAndGroups: [{ categoryGroup: 'allLogs' }]
        metricCategories: []
      }
    ]
  }
  dependsOn: [registryRg]
}

output registryResourceId string = registry.outputs.resourceId
output loginServer string = registry.outputs.loginServer
output registryResourceGroupName string = resourceGroupName
output registryPrivateEndpoints array = registry.outputs.privateEndpoints
