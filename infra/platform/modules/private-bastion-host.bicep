// Private-only form of the Bastion AVM resource contract. No public IP branch.
targetScope = 'resourceGroup'

param name string
param location string
param virtualNetworkResourceId string
param scaleUnits int
param logAnalyticsWorkspaceResourceId string
param tags object = {}

resource bastion 'Microsoft.Network/bastionHosts@2024-05-01' = {
  name: name
  location: location
  tags: tags
  sku: { name: 'Premium' }
  properties: {
    enablePrivateOnlyBastion: true
    enableIpConnect: true
    enableTunneling: true
    enableSessionRecording: false
    scaleUnits: scaleUnits
    ipConfigurations: [{
      name: 'IpConfAzureBastionSubnet'
      properties: { subnet: { id: '${virtualNetworkResourceId}/subnets/AzureBastionSubnet' } }
    }]
  }
}

resource audit 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'platform-bastion-audit'
  scope: bastion
  properties: {
    workspaceId: logAnalyticsWorkspaceResourceId
    logs: [{ category: 'BastionAuditLogs', enabled: true }]
  }
}

output resourceId string = bastion.id
