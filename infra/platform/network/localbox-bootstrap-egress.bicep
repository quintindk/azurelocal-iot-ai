// Add one group to an existing platform firewall policy. Do not replay shared rules.
targetScope = 'resourceGroup'

param firewallPolicyName string
param ruleCollectionGroupName string = 'LocalBox-Bootstrap-Egress'
@minValue(100)
@maxValue(65000)
param ruleCollectionGroupPriority int = 210

@description('Verified outer host IPv4 address used by guest SNAT. Supply a literal address without a prefix.')
@minLength(7)
@maxLength(15)
param hostSourceIp string

@description('Reviewed, exact HTTPS hostnames for the pinned Azure Local release and registration region. Do not pass wildcard names or URLs.')
@minLength(1)
param httpsFqdns string[]

@description('Reviewed, exact HTTP hostnames for certificate revocation and trust updates. Standard matches the hostname, not a URL path.')
param httpCertificateFqdns string[] = []

var source = '${hostSourceIp}/32'
var httpsRule = {
  name: 'localbox-bootstrap-https'
  ruleType: 'ApplicationRule'
  sourceAddresses: [source]
  protocols: [{ protocolType: 'Https', port: 443 }]
  targetFqdns: httpsFqdns
  terminateTLS: false
  ipv6Rule: false
}
var httpCertificateRule = {
  name: 'localbox-certificate-http'
  ruleType: 'ApplicationRule'
  sourceAddresses: [source]
  protocols: [{ protocolType: 'Http', port: 80 }]
  targetFqdns: httpCertificateFqdns
  terminateTLS: false
  ipv6Rule: false
}
var rules = concat([httpsRule], empty(httpCertificateFqdns) ? [] : [httpCertificateRule])

resource firewallPolicy 'Microsoft.Network/firewallPolicies@2024-05-01' existing = {
  name: firewallPolicyName
}

resource group 'Microsoft.Network/firewallPolicies/ruleCollectionGroups@2024-05-01' = {
  parent: firewallPolicy
  name: ruleCollectionGroupName
  properties: {
    priority: ruleCollectionGroupPriority
    ruleCollections: [{
      name: 'LocalBox-Bootstrap-Allow'
      priority: 100
      ruleCollectionType: 'FirewallPolicyFilterRuleCollection'
      action: { type: 'Allow' }
      rules: rules
    }]
  }
}

output ruleCollectionGroupId string = group.id
output trafficVerified bool = false
