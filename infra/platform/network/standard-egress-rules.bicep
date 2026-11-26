// One shared group. Common ports never consume historical workload FQDN lists.
targetScope = 'resourceGroup'

param firewallPolicyName string = 'afwp-platform-san-1'
param sourcePrefixes string[] = ['10.200.16.0/24']
param dnsResolverAddresses string[] = ['10.200.8.4']
@minLength(1)
@description('Approved HTTP(S) destinations. Extend this list after dependency review.')
#disable-next-line no-hardcoded-env-urls // Public Azure service allowlist. Override for the target cloud.
param approvedWebFqdns string[] = ['login.microsoftonline.com', 'management.azure.com', '*.his.arc.azure.com', '*.guestconfiguration.azure.com', '*.arc.azure.net', '*.dp.kubernetesconfiguration.azure.com', 'mcr.microsoft.com', '*.data.mcr.microsoft.com', 'windowsupdate.microsoft.com', '*.windowsupdate.microsoft.com']
var policy = loadJsonContent('./standard-egress-policy.json')

var commonNetworkRules = [for rule in policy.commonNetworkRules: {
  name: rule.name
  ruleType: 'NetworkRule'
  ipProtocols: rule.ipProtocols
  sourceAddresses: sourcePrefixes
  sourceIpGroups: []
  destinationAddresses: rule.destinationScope == 'public' ? policy.publicDestinationPrefixes : dnsResolverAddresses
  destinationFqdns: []
  destinationIpGroups: []
  destinationPorts: rule.destinationPorts
  ipv6Rule: false
}]

// The provider materialises this default. State it explicitly for no-change
// reconciliation rather than repeatedly proposing deletion of the false flag.
var nonCommonNetworkRules = [for rule in policy.nonCommonNetworkRules: union(rule, { ipv6Rule: false })]
var nonCommonApplicationRules = [for rule in policy.nonCommonApplicationRules: union(rule, { ipv6Rule: false, sourceAddresses: sourcePrefixes })]

resource firewallPolicy 'Microsoft.Network/firewallPolicies@2024-05-01' existing = {
  name: firewallPolicyName
}

resource group 'Microsoft.Network/firewallPolicies/ruleCollectionGroups@2024-05-01' = {
  parent: firewallPolicy
  name: policy.ruleCollectionGroupName
  properties: {
    priority: policy.ruleCollectionGroupPriority
    ruleCollections: [
      {
        name: 'Shared-Common-Network'
        priority: 100
        ruleCollectionType: 'FirewallPolicyFilterRuleCollection'
        action: { type: 'Allow' }
        rules: concat(commonNetworkRules, nonCommonNetworkRules)
      }
      {
        name: 'Shared-Common-Web'
        priority: 200
        ruleCollectionType: 'FirewallPolicyFilterRuleCollection'
        action: { type: 'Allow' }
        rules: concat([
          {
            name: 'common-web'
            ruleType: 'ApplicationRule'
            sourceAddresses: sourcePrefixes
            sourceIpGroups: []
            protocols: policy.commonWebProtocols
            targetFqdns: approvedWebFqdns
            targetUrls: []
            fqdnTags: []
            webCategories: []
            destinationAddresses: []
            httpHeadersToInsert: []
            terminateTLS: false
            ipv6Rule: false
          }
        ], nonCommonApplicationRules)
      }
    ]
  }
}

output ruleCollectionGroupId string = group.id
output trafficVerified bool = false
