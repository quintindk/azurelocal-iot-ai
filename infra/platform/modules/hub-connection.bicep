// =============================================================================
// Glue module: a single hub<->spoke connection (raw ARM)
// -----------------------------------------------------------------------------
// AVM publishes no module for virtualHubs/hubVirtualNetworkConnections, so this
// thin resourceGroup-scoped module wraps the raw child resource. It is invoked
// by modules/landing-zone-vnet.bicep, scoped into the connectivity hub RG (which
// may be in a different subscription than the spoke).
//
// The connection auto-creates the hub<->spoke peering on both sides and inherits
// the hub's routing intent. routingConfiguration is intentionally OMITTED: with
// routing intent enabled the platform auto-populates it, and setting it raises
// ConnectionRoutingConfigConflictsWithRoutingIntent.
// =============================================================================

@description('Name of the existing Virtual WAN hub.')
param hubName string

@description('Name of the hub virtual network connection.')
param connectionName string

@description('Resource ID of the remote (spoke) virtual network.')
param remoteVirtualNetworkResourceId string

@description('Set false to exclude the connection from the Internet routing-intent policy (keeps its 0.0.0.0/0 direct, e.g. Azure Bastion). Defaults to true.')
param enableInternetSecurity bool = true

resource virtualHub 'Microsoft.Network/virtualHubs@2024-05-01' existing = {
  name: hubName
}

resource connection 'Microsoft.Network/virtualHubs/hubVirtualNetworkConnections@2024-05-01' = {
  parent: virtualHub
  name: connectionName
  properties: {
    remoteVirtualNetwork: {
      id: remoteVirtualNetworkResourceId
    }
    allowHubToRemoteVnetTransit: true
    allowRemoteVnetToUseHubVnetGateways: true
    enableInternetSecurity: enableInternetSecurity
  }
}

output connectionResourceId string = connection.id
