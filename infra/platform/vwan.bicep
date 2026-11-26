targetScope = 'resourceGroup'

// ---------------------------------------------------------------------------
// Parameters
// ---------------------------------------------------------------------------

@description('Azure region for the Virtual WAN resource. The vWAN is global; this only sets where the ARM resource metadata lives (kept in the SAN connectivity RG region).')
param location string = 'southafricanorth'

@description('Name of the (global) Virtual WAN.')
param vwanName string = 'vwan-platform-1'

@description('Allow branch-to-branch (and hub-to-hub) traffic across the Virtual WAN backbone.')
param allowBranchToBranchTraffic bool = true

@description('Tags applied to the Virtual WAN.')
param tags object = {
  purpose: 'governed-edge'
}

// ---------------------------------------------------------------------------
// Virtual WAN (AVM)
// ---------------------------------------------------------------------------

module vwan 'br/public:avm/res/network/virtual-wan:0.4.3' = {
  name: 'deploy-vwan'
  params: {
    name: vwanName
    location: location
    type: 'Standard'
    allowBranchToBranchTraffic: allowBranchToBranchTraffic
    tags: tags
  }
}

// ---------------------------------------------------------------------------
// Outputs (feed both connectivity.*.bicepparam via a hardcoded id, and any
// tooling that needs the vWAN id after a deploy)
// ---------------------------------------------------------------------------

output virtualWanResourceId string = vwan.outputs.resourceId
output virtualWanName string = vwanName
