// Shared edge/LocalBox foundation only. No VM, PaaS service, extension or access grant.
targetScope = 'subscription'

param location string = 'southafricanorth'
param networkResourceGroupName string = 'rg-edge-network-san-1'
param workloadResourceGroupName string = 'rg-edge-mgmt-san-1'
param azureLocalInstanceLocation string = 'westeurope'
param localBoxResourceGroupName string = 'rg-localbox-arc-1'
param vnetName string = 'vnet-edge-san-1'
param vnetAddressPrefix string = '10.200.16.0/22'
param hostSubnetPrefix string = '10.200.16.0/24'
param privateEndpointSubnetPrefix string = '10.200.17.0/26'
@description('Enable port-scoped host NSG exceptions only after the shared Standard firewall policy is installed. Does not attest runtime/platform readiness.')
param localBoxPlatformEgressConfigured bool = false
param dnsServers string[] = ['10.200.8.4']
param firewallPrivateIp string
param bastionSubnetPrefix string = '10.200.4.0/26'
param vpnClientPoolPrefix string = '10.200.12.0/24'
param hubSubscriptionId string
param hubResourceGroupName string = 'rg-connectivity-san-1'
param hubName string = 'vhub-platform-san-1'
param hubConnectionName string = 'peer-to-vnet-edge-san-1'
param dnsResourceGroupName string = 'rg-dns-san-1'
param privateDnsZoneNames string[] = [
  'privatelink.blob.${environment().suffixes.storage}'
  'privatelink.azurecr.io'
  'privatelink.vaultcore.azure.net'
  'privatelink.azure-devices.net'
  'privatelink.servicebus.windows.net'
]
param tags object = {
  project: 'edge'
  environment: 'lab'
  purpose: 'edge-localbox-foundation'
}

var hostNsgName = 'nsg-edge-localbox-san-1'
var peNsgName = 'nsg-edge-pe-san-1'
var routeTableName = 'rt-edge-san-1'
var localBoxEgress = loadJsonContent('./edge-localbox-egress-policy.json')
var hostPlatformRules = [for rule in localBoxEgress.hostNsgRules: {
  name: rule.name
  properties: union(rule.properties, { sourceAddressPrefix: hostSubnetPrefix })
}]
var standardEgress = loadJsonContent('../platform/network/standard-egress-policy.json')
var commonHostNsgRules = [for rule in standardEgress.clientNsgRules: {
  name: rule.name
  properties: union(rule.properties, { sourceAddressPrefix: hostSubnetPrefix })
}]

module workloadGroup 'br/public:avm/res/resources/resource-group:0.4.3' = {
  name: 'deploy-edge-workload-rg'
  params: {
    name: workloadResourceGroupName
    location: location
    tags: tags
  }
}

module localBoxGroup 'br/public:avm/res/resources/resource-group:0.4.3' = {
  name: 'deploy-edge-localbox-rg'
  params: {
    name: localBoxResourceGroupName
    location: azureLocalInstanceLocation
    tags: tags
  }
}

module network '../platform/modules/landing-zone-vnet.bicep' = {
  name: 'deploy-edge-shared-network'
  params: {
    location: location
    resourceGroupName: networkResourceGroupName
    vnetName: vnetName
    vnetAddressPrefixes: [vnetAddressPrefix]
    dnsServers: dnsServers
    tags: tags
    routeTableName: routeTableName
    disableBgpRoutePropagation: false
    routes: [
      {
        name: 'default-to-platform-firewall'
        properties: {
          addressPrefix: '0.0.0.0/0'
          nextHopType: 'VirtualAppliance'
          nextHopIpAddress: firewallPrivateIp
        }
      }
    ]
    additionalNsgs: [
      {
        name: hostNsgName
        securityRules: concat([
          {
            name: 'Allow-Bastion-Administration'
            properties: {
              priority: 100
              direction: 'Inbound'
              access: 'Allow'
              protocol: 'Tcp'
              sourceAddressPrefix: bastionSubnetPrefix
              sourcePortRange: '*'
              destinationAddressPrefix: hostSubnetPrefix
              destinationPortRanges: ['22', '3389']
            }
          }
          {
            name: 'Deny-Other-Inbound'
            properties: {
              priority: 4000
              direction: 'Inbound'
              access: 'Deny'
              protocol: '*'
              sourceAddressPrefix: '*'
              sourcePortRange: '*'
              destinationAddressPrefix: '*'
              destinationPortRange: '*'
            }
          }
          {
            // Retained fallback deny. Approved platform-port exceptions, when
            // enabled, have higher priority and use the shared Standard firewall
            // policy. No runtime readiness is implied.
            name: 'Deny-Internet-Pending-Platform-Allowlist'
            properties: {
              priority: 4000
              direction: 'Outbound'
              access: 'Deny'
              protocol: '*'
              sourceAddressPrefix: '*'
              sourcePortRange: '*'
              destinationAddressPrefix: 'Internet'
              destinationPortRange: '*'
            }
          }
        ], localBoxPlatformEgressConfigured ? hostPlatformRules : [], commonHostNsgRules)
      }
      {
        name: peNsgName
        securityRules: [
          {
            name: 'Allow-Approved-Private-Service-Clients'
            properties: {
              priority: 100
              direction: 'Inbound'
              access: 'Allow'
              protocol: 'Tcp'
              sourceAddressPrefixes: [hostSubnetPrefix, vpnClientPoolPrefix]
              sourcePortRange: '*'
              destinationAddressPrefix: privateEndpointSubnetPrefix
              destinationPortRanges: ['443', '5671', '8883']
            }
          }
          {
            name: 'Deny-Other-Inbound'
            properties: {
              priority: 4000
              direction: 'Inbound'
              access: 'Deny'
              protocol: '*'
              sourceAddressPrefix: '*'
              sourcePortRange: '*'
              destinationAddressPrefix: '*'
              destinationPortRange: '*'
            }
          }
          {
            name: 'Deny-Internet-Outbound'
            properties: {
              priority: 4000
              direction: 'Outbound'
              access: 'Deny'
              protocol: '*'
              sourceAddressPrefix: '*'
              sourcePortRange: '*'
              destinationAddressPrefix: 'Internet'
              destinationPortRange: '*'
            }
          }
        ]
      }
    ]
    subnets: [
      {
        name: 'snet-localbox-host'
        addressPrefix: hostSubnetPrefix
        nsgResourceId: resourceId(subscription().subscriptionId, networkResourceGroupName, 'Microsoft.Network/networkSecurityGroups', hostNsgName)
        associateRouteTable: true
        defaultOutboundAccess: false
        privateEndpointNetworkPolicies: 'Enabled'
      }
      {
        name: 'snet-private-endpoints'
        addressPrefix: privateEndpointSubnetPrefix
        nsgResourceId: resourceId(subscription().subscriptionId, networkResourceGroupName, 'Microsoft.Network/networkSecurityGroups', peNsgName)
        associateRouteTable: true
        defaultOutboundAccess: false
        privateEndpointNetworkPolicies: 'Enabled'
      }
    ]
    hubSubscriptionId: hubSubscriptionId
    hubResourceGroupName: hubResourceGroupName
    hubName: hubName
    hubConnectionName: hubConnectionName
    enableInternetSecurity: true
  }
}

module dnsLinks '../platform/modules/private-dns-vnet-links.bicep' = {
  name: 'deploy-edge-central-dns-links'
  scope: resourceGroup(hubSubscriptionId, dnsResourceGroupName)
  dependsOn: [network]
  params: {
    zoneNames: privateDnsZoneNames
    vnetResourceId: resourceId(subscription().subscriptionId, networkResourceGroupName, 'Microsoft.Network/virtualNetworks', vnetName)
    tags: tags
  }
}

output tenantId string = tenant().tenantId
output subscriptionId string = subscription().subscriptionId
output location string = location
output networkResourceGroupId string = '/subscriptions/${subscription().subscriptionId}/resourceGroups/${networkResourceGroupName}'
output workloadResourceGroupId string = workloadGroup.outputs.resourceId
output localBoxResourceGroupId string = localBoxGroup.outputs.resourceId
output vnetResourceId string = network.outputs.vnetResourceId
output vnetAddressPrefixes array = [vnetAddressPrefix]
output hostSubnetResourceId string = resourceId(subscription().subscriptionId, networkResourceGroupName, 'Microsoft.Network/virtualNetworks/subnets', vnetName, 'snet-localbox-host')
output privateEndpointSubnetResourceId string = resourceId(subscription().subscriptionId, networkResourceGroupName, 'Microsoft.Network/virtualNetworks/subnets', vnetName, 'snet-private-endpoints')
output hostSubnetPrefix string = hostSubnetPrefix
output privateEndpointSubnetPrefix string = privateEndpointSubnetPrefix
output hostNsgResourceId string = resourceId(subscription().subscriptionId, networkResourceGroupName, 'Microsoft.Network/networkSecurityGroups', hostNsgName)
output privateEndpointNsgResourceId string = resourceId(subscription().subscriptionId, networkResourceGroupName, 'Microsoft.Network/networkSecurityGroups', peNsgName)
output routeTableResourceId string = resourceId(subscription().subscriptionId, networkResourceGroupName, 'Microsoft.Network/routeTables', routeTableName)
output dnsServers array = dnsServers
output hubConnectionResourceId string = resourceId(hubSubscriptionId, hubResourceGroupName, 'Microsoft.Network/virtualHubs/hubVirtualNetworkConnections', hubName, hubConnectionName)
output privateDnsZoneResourceIds array = [for zone in privateDnsZoneNames: resourceId(hubSubscriptionId, dnsResourceGroupName, 'Microsoft.Network/privateDnsZones', zone)]
output privateDnsLinkResourceIds array = dnsLinks.outputs.resourceIds
output platformPublicEgressReady bool = false
output platformEgressConfigured bool = localBoxPlatformEgressConfigured
output nestedNetworkReady bool = false
