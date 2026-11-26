targetScope = 'subscription'

// ---------------------------------------------------------------------------
// Parameters
// ---------------------------------------------------------------------------

@description('Azure region for the Bastion spoke.')
param location string = 'southafricanorth'

@description('Name of the Bastion spoke resource group.')
param resourceGroupName string = 'rg-bastion-san-1'

@description('Name of the Bastion spoke virtual network.')
param vnetName string = 'vnet-bastion-san-1'

@description('Address space for the Bastion spoke vnet.')
param vnetAddressPrefixes string[] = [
  '10.200.4.0/24'
]

@description('AzureBastionSubnet prefix. Must be /26 or larger and named AzureBastionSubnet.')
param bastionSubnetPrefix string = '10.200.4.0/26'

@description('Name of the Azure Bastion host.')
param bastionHostName string = 'bas-platform-san-1'


@minValue(2)
@description('Bastion host instances. Initial minimum 2; review cost before provisioning.')
param bastionScaleUnits int = 2

@description('Existing common workspace for Bastion audit metadata, not session recordings.')
param logAnalyticsWorkspaceResourceId string

// ---------------------------------------------------------------------------
// Hub wiring (connectivity.bicep outputs)
// ---------------------------------------------------------------------------

@description('Subscription ID of the connectivity subscription hosting the hub.')
param hubSubscriptionId string

@description('Resource group of the Virtual WAN hub.')
param hubResourceGroupName string = 'rg-connectivity-san-1'

@description('Name of the Virtual WAN hub. Output virtualHubName of connectivity.bicep.')
param hubName string = 'vhub-platform-san-1'

@description('Name of the hub<->spoke connection. Keep stable: identity of the connection on the hub.')
param hubConnectionName string = 'peer-to-vnet-bastion-san-1'

@description('Tags applied to every resource.')
param tags object = {
  purpose: 'governed-edge'
}

// ---------------------------------------------------------------------------
// Vended landing-zone vnet
// -----------------------------------------------------------------------------
// No NSG and no route table: the AzureBastionSubnet must not carry a UDR forcing
// 0.0.0.0/0 to the firewall, and routing intent handles hub routing. The hub
// connection sets enableInternetSecurity = false. Do not add a default-route
// detour to this management subnet or mistake that flag for public ingress.
// ---------------------------------------------------------------------------

module landingZone 'modules/landing-zone-vnet.bicep' = {
  name: 'deploy-bastion-landing-zone'
  params: {
    location: location
    resourceGroupName: resourceGroupName
    vnetName: vnetName
    vnetAddressPrefixes: vnetAddressPrefixes
    tags: tags
    dnsServers: []
    subnets: [
      {
        name: 'AzureBastionSubnet'
        addressPrefix: bastionSubnetPrefix
        defaultOutboundAccess: false
      }
    ]
    hubSubscriptionId: hubSubscriptionId
    hubResourceGroupName: hubResourceGroupName
    hubName: hubName
    hubConnectionName: hubConnectionName
    enableInternetSecurity: false
  }
}

// ---------------------------------------------------------------------------
// Azure Bastion host (AVM)
// ---------------------------------------------------------------------------

module bastionHost 'modules/private-bastion-host.bicep' = {
  name: 'deploy-bastion-host'
  scope: resourceGroup(resourceGroupName)
  params: {
    name: bastionHostName
    location: location
    virtualNetworkResourceId: landingZone.outputs.vnetResourceId
    scaleUnits: bastionScaleUnits
    logAnalyticsWorkspaceResourceId: logAnalyticsWorkspaceResourceId
    tags: tags
  }
}

// ---------------------------------------------------------------------------
// Outputs
// ---------------------------------------------------------------------------

output resourceGroupName string = resourceGroupName
output vnetResourceId string = landingZone.outputs.vnetResourceId
output bastionSubnetPrefix string = bastionSubnetPrefix
output bastionVnetAddressPrefixes array = vnetAddressPrefixes
output bastionHostResourceId string = bastionHost.outputs.resourceId
