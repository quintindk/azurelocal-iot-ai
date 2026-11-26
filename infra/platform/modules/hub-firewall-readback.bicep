targetScope = 'resourceGroup'

param firewallName string

resource firewall 'Microsoft.Network/azureFirewalls@2025-05-01' existing = {
  name: firewallName
}

output privateIp string = firewall.properties.hubIPAddresses.privateIPAddress!
