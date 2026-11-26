// Deploy only AFTER the scoped firewall policy has been applied and read back.
// Own two leaf security rules, not the NSG/subnets/VNet or administration rules.
targetScope = 'resourceGroup'

param hostNsgName string = 'nsg-edge-localbox-san-1'
param hostSubnetPrefix string
var policy = loadJsonContent('./edge-localbox-egress-policy.json')

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' existing = {
  name: hostNsgName
}

resource rules 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = [for rule in policy.hostNsgRules: {
  parent: nsg
  name: rule.name
  properties: union(rule.properties, { sourceAddressPrefix: hostSubnetPrefix })
}]

output securityRuleResourceIds array = [for (rule, i) in policy.hostNsgRules: rules[i].id]
output platformEgressConfigured bool = true
output trafficVerified bool = false
