// Add two outbound rules only. Never replay the NSG, subnet, route or inbound rules.
targetScope = 'resourceGroup'

param nsgName string
param sourcePrefix string
var policy = loadJsonContent('./standard-egress-policy.json')

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' existing = {
  name: nsgName
}

resource rules 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = [for rule in policy.clientNsgRules: {
  parent: nsg
  name: rule.name
  properties: union(rule.properties, { sourceAddressPrefix: sourcePrefix })
}]

output trafficVerified bool = false
