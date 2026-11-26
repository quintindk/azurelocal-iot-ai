// Existing policy settings, its one shared group and existing audit destination only.
// Supply only reviewed writable properties from a fresh policy and diagnostics readback.
targetScope = 'resourceGroup'

param sourcePrefixes string[] = ['10.200.16.0/24']
param dnsResolverAddresses string[] = ['10.200.8.4']
@minLength(1)
@description('Approved HTTP(S) destinations. Extend this list after dependency review.')
#disable-next-line no-hardcoded-env-urls // Public Azure service allowlist. Override for the target cloud.
param approvedWebFqdns string[] = ['login.microsoftonline.com', 'management.azure.com', '*.his.arc.azure.com', '*.guestconfiguration.azure.com', '*.arc.azure.net', '*.dp.kubernetesconfiguration.azure.com', 'mcr.microsoft.com', '*.data.mcr.microsoft.com', 'windowsupdate.microsoft.com', '*.windowsupdate.microsoft.com']

param location string = resourceGroup().location
param currentPolicyProperties object
param currentPolicyTags object
param currentDiagnosticProperties object
param firewallPolicyName string = 'afwp-platform-san-1'
param firewallName string = 'afw-platform-san-1'
param diagnosticSettingName string = 'platform-firewall-logs'
var policy = loadJsonContent('./standard-egress-policy.json')

resource firewall 'Microsoft.Network/azureFirewalls@2024-05-01' existing = {
  name: firewallName
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: firewall
  name: diagnosticSettingName
  properties: currentDiagnosticProperties
}

resource firewallPolicy 'Microsoft.Network/firewallPolicies@2024-05-01' = {
  name: firewallPolicyName
  location: location
  tags: currentPolicyTags
  dependsOn: [diagnostics]
  properties: union(currentPolicyProperties, {
    sku: { tier: policy.firewallTier }
    threatIntelMode: policy.threatIntelMode
  })
}

module rules 'standard-egress-rules.bicep' = {
  name: 'deploy-standard-shared-egress-rules'
  params: {
    firewallPolicyName: firewallPolicyName
    sourcePrefixes: sourcePrefixes
    dnsResolverAddresses: dnsResolverAddresses
    approvedWebFqdns: approvedWebFqdns
  }
  dependsOn: [firewallPolicy]
}

output ruleCollectionGroupId string = rules.outputs.ruleCollectionGroupId
output trafficVerified bool = false
output tlsInspectionEnabled bool = false
