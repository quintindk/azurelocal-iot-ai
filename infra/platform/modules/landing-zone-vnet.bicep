// =============================================================================
// Landing-zone vnet: reusable governed-spoke vending unit (AVM-based)
// -----------------------------------------------------------------------------
// Vends ONE governed spoke into a workload/management subscription and wires it
// to the Virtual WAN hub, so the consumer just gets a ready-to-use vnet:
//   * resource group
//   * optional baseline NSG (created only when securityRules is non-empty)
//   * optional route table / UDR (created only when routes is non-empty)
//   * the spoke vnet + subnets (each subnet opts in/out of the NSG + route table)
//   * the hub<->spoke connection (raw ARM, scoped CROSS-SUBSCRIPTION into the
//     connectivity hub RG). The connection auto-creates the hub<->spoke peering
//     on both sides and inherits the hub's routing intent.
//
// Deployed at subscription scope (the spoke subscription). The hub connection is
// the only resource that lands in the connectivity subscription, so the
// deploying principal needs write access (e.g. Network Contributor) on the
// connectivity hub resource group as well as the spoke subscription.
//
// AVM publishes no module for hubVirtualNetworkConnections, so that single child
// resource is raw ARM (see modules/hub-connection.bicep).
// =============================================================================

targetScope = 'subscription'

// ---------------------------------------------------------------------------
// Spoke parameters
// ---------------------------------------------------------------------------

@description('Azure region for the spoke resources.')
param location string

@description('Name of the spoke resource group (created by this module).')
param resourceGroupName string

@description('Name of the spoke virtual network.')
param vnetName string

@description('Address space for the spoke vnet.')
param vnetAddressPrefixes string[]

@description('Subnets to create in the spoke vnet.')
param subnets subnetType[]

@description('Optional. Baseline NSG name. Required when securityRules is non-empty.')
param nsgName string = ''

@description('Optional. NSG security rules. When empty no NSG is created and no subnet can reference one.')
param securityRules array = []

@description('Optional. Route table name. Required when routes is non-empty.')
param routeTableName string = ''

@description('Optional. Route table routes (e.g. 0.0.0.0/0 -> firewall). When empty no route table is created.')
param routes array = []

@description('Keep BGP route propagation ENABLED (false) so the spoke learns hub-advertised routes (e.g. the Bastion prefix) as more-specific routes. Only relevant when a route table is created.')
param disableBgpRoutePropagation bool = false

@description('Optional. Additional NSGs to create in the spoke RG (beyond the single baseline NSG), for subnets that need distinct rules. Each item: { name, securityRules }. A subnet attaches one by setting its nsgResourceId to resourceId(\'Microsoft.Network/networkSecurityGroups\', <name>).')
param additionalNsgs array = []

@description('Optional. Additional route tables to create in the spoke RG (beyond the single baseline route table), for subnets that need distinct routes. Each item: { name, routes, disableBgpRoutePropagation? }. A subnet attaches one by setting its routeTableResourceId to resourceId(\'Microsoft.Network/routeTables\', <name>).')
param additionalRouteTables array = []

@description('Custom DNS servers for the spoke vnet. Defaults to the central DNS Private Resolver inbound IP so vended spokes resolve private-link zones. Set to [] to fall back to Azure-provided DNS (used by the DNS spoke itself to avoid pointing at its own not-yet-existing resolver).')
param dnsServers string[] = [
  '10.200.8.4'
]

@description('Tags applied to every resource.')
param tags object = {}

// ---------------------------------------------------------------------------
// Hub connection parameters
// ---------------------------------------------------------------------------

@description('Subscription ID of the connectivity subscription that hosts the Virtual WAN hub.')
param hubSubscriptionId string

@description('Resource group of the Virtual WAN hub.')
param hubResourceGroupName string

@description('Name of the Virtual WAN hub to connect this spoke to.')
param hubName string

@description('Name of the hub<->spoke connection. Keep stable: it is the identity of the connection on the hub.')
param hubConnectionName string

@description('Set false to exclude this connection from the Internet routing-intent policy (e.g. Azure Bastion, which needs direct internet). Defaults to true.')
param enableInternetSecurity bool = true

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

type subnetType = {
  @description('Subnet name. For an Azure Bastion subnet this MUST be exactly "AzureBastionSubnet".')
  name: string
  @description('Subnet address prefix.')
  addressPrefix: string
  @description('Optional. Associate the baseline NSG with this subnet. Defaults to false.')
  associateNsg: bool?
  @description('Optional. Associate the route table with this subnet. MUST stay false/unset for AzureBastionSubnet. Defaults to false.')
  associateRouteTable: bool?
  @description('Optional. Resource ID of an EXTERNALLY-declared NSG to attach to THIS subnet only (overrides the module baseline NSG). Use when one subnet needs different rules than the shared baseline.')
  nsgResourceId: string?
  @description('Optional. Resource ID of an EXTERNALLY-declared route table to attach to THIS subnet only (overrides the module baseline route table). Use when one subnet needs a distinct route policy.')
  routeTableResourceId: string?
  @description('Optional. Disable default outbound access on the subnet. Defaults to true.')
  defaultOutboundAccess: bool?
  @description('Optional. Private endpoint network policies. Defaults to Disabled.')
  privateEndpointNetworkPolicies: ('Disabled' | 'Enabled' | 'NetworkSecurityGroupEnabled' | 'RouteTableEnabled')?
  @description('Optional. Service to delegate this subnet to (e.g. "Microsoft.Network/dnsResolvers"). Defaults to none.')
  delegation: string?
}

// ---------------------------------------------------------------------------
// Resource group (AVM)
// ---------------------------------------------------------------------------

module rg 'br/public:avm/res/resources/resource-group:0.4.3' = {
  name: 'deploy-lz-rg-${vnetName}'
  params: {
    name: resourceGroupName
    location: location
    tags: tags
  }
}

// ---------------------------------------------------------------------------
// Baseline NSG (AVM) - only when security rules are supplied
// ---------------------------------------------------------------------------

module nsg 'br/public:avm/res/network/network-security-group:0.5.3' = if (!empty(securityRules)) {
  name: 'deploy-lz-nsg-${vnetName}'
  scope: resourceGroup(resourceGroupName)
  dependsOn: [
    rg
  ]
  params: {
    name: nsgName
    location: location
    tags: tags
    securityRules: securityRules
  }
}

// ---------------------------------------------------------------------------
// Route table (AVM) - only when routes are supplied
// ---------------------------------------------------------------------------

module routeTable 'br/public:avm/res/network/route-table:0.5.0' = if (!empty(routes)) {
  name: 'deploy-lz-rt-${vnetName}'
  scope: resourceGroup(resourceGroupName)
  dependsOn: [
    rg
  ]
  params: {
    name: routeTableName
    location: location
    disableBgpRoutePropagation: disableBgpRoutePropagation
    tags: tags
    routes: routes
  }
}

// ---------------------------------------------------------------------------
// Additional NSGs / route tables - for subnets needing rules or routes distinct
// from the baseline. Created in the spoke RG before the VNet; subnets attach them by
// resourceId() via the subnet nsgResourceId / routeTableResourceId fields.
// ---------------------------------------------------------------------------

module additionalNsg 'br/public:avm/res/network/network-security-group:0.5.3' = [
  for n in additionalNsgs: {
    // Deployment names are capped at 64 chars by ARM. The NSG name is already
    // unique within the spoke RG (which is this module deployment's scope), so
    // the vnet name is redundant here - including it overflowed the cap on
    // realistic names, e.g. vnet-meridian-sec-1 + nsg-meridian-sec-1-privatelink.
    name: take('deploy-lz-nsg-${n.name}', 64)
    scope: resourceGroup(resourceGroupName)
    dependsOn: [
      rg
    ]
    params: {
      name: n.name
      location: location
      tags: tags
      securityRules: n.securityRules
    }
  }
]

module additionalRouteTable 'br/public:avm/res/network/route-table:0.5.0' = [
  for rt in additionalRouteTables: {
    // Same 64-char cap as additionalNsg above.
    name: take('deploy-lz-rt-${rt.name}', 64)
    scope: resourceGroup(resourceGroupName)
    dependsOn: [
      rg
    ]
    params: {
      name: rt.name
      location: location
      tags: tags
      disableBgpRoutePropagation: rt.?disableBgpRoutePropagation ?? false
      routes: rt.routes
    }
  }
]

// ---------------------------------------------------------------------------
// Spoke virtual network (AVM)
// ---------------------------------------------------------------------------

module vnet 'br/public:avm/res/network/virtual-network:0.9.0' = {
  name: 'deploy-lz-vnet-${vnetName}'
  scope: resourceGroup(resourceGroupName)
  dependsOn: [
    rg
    additionalNsg
    additionalRouteTable
  ]
  params: {
    name: vnetName
    location: location
    addressPrefixes: vnetAddressPrefixes
    tags: tags
    dnsServers: empty(dnsServers) ? null : dnsServers
    subnets: [
      for s in subnets: {
        name: s.name
        addressPrefix: s.addressPrefix
        networkSecurityGroupResourceId: s.?nsgResourceId ?? ((s.?associateNsg ?? false) && !empty(securityRules) ? nsg!.outputs.resourceId : null)
        routeTableResourceId: s.?routeTableResourceId ?? ((s.?associateRouteTable ?? false) && !empty(routes) ? routeTable!.outputs.resourceId : null)
        defaultOutboundAccess: s.?defaultOutboundAccess ?? false
        privateEndpointNetworkPolicies: s.?privateEndpointNetworkPolicies ?? 'Disabled'
        delegation: s.?delegation
      }
    ]
  }
}

// ---------------------------------------------------------------------------
// Hub<->spoke connection (raw ARM, CROSS-SUBSCRIPTION into the connectivity RG)
// -----------------------------------------------------------------------------
// Auto-creates the hub<->spoke peering on both sides and inherits the hub's
// routing intent. routingConfiguration is intentionally OMITTED: with routing
// intent enabled the platform auto-populates it, and setting it explicitly
// raises ConnectionRoutingConfigConflictsWithRoutingIntent. enableInternetSecurity
// = false excludes the connection from the Internet policy (keeps Bastion's
// 0.0.0.0/0 direct). Requires the hub's routing intent to already exist, which
// holds because connectivity.bicep is always deployed before any spoke.
// ---------------------------------------------------------------------------

module hubConnection 'hub-connection.bicep' = {
  name: 'deploy-lz-hubconn-${vnetName}'
  scope: resourceGroup(hubSubscriptionId, hubResourceGroupName)
  params: {
    hubName: hubName
    connectionName: hubConnectionName
    remoteVirtualNetworkResourceId: vnet.outputs.resourceId
    enableInternetSecurity: enableInternetSecurity
  }
}

// ---------------------------------------------------------------------------
// Outputs
// ---------------------------------------------------------------------------

output resourceGroupName string = resourceGroupName
output vnetResourceId string = vnet.outputs.resourceId
output subnetResourceIds array = vnet.outputs.subnetResourceIds
output subnetNames array = vnet.outputs.subnetNames
