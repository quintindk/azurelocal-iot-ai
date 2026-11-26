// Deploy into the pre-existing compute resource group. Neither this entrypoint
// nor the host module owns the spoke. Register the nested cluster in its own RG.
targetScope = 'resourceGroup'

param computeLocation string
param azureLocalInstanceLocation string
@description('Existing Azure Local + Arc resource group in this subscription, distinct from the outer VM RG.')
param azureLocalResourceGroup string
@description('Existing Azure resource ID for the vended snet-localbox-host subnet in the compute region.')
param hostSubnetResourceId string
param adminUsername string
@secure()
@minLength(12)
@maxLength(123)
param adminPassword string
@description('Marketplace image version inspected in the compute region. Avoid latest.')
param imageVersion string
param vmSize string = 'Standard_E64s_v6'
@allowed([256, 512])
@description('GiB per data disk. Size all eight for the approved guest VHD and free-space budget before creating the host.')
param dataDiskSizeGiB int = 256
@maxLength(15)
param vmName string = 'LocalBox-Client'
param tags object = {}
@allowed([true])
param hostPlanApproved bool
@description('Reviewed command for an immutable host-local bootstrap script. No credentials in the command.')
@secure()
param bootstrapCommand string = ''
param enableBootstrap bool = false

module host 'modules/host.governed.bicep' = {
  name: 'governed-localbox-${vmName}'
  params: {
    location: computeLocation
    azureLocalInstanceLocation: azureLocalInstanceLocation
    azureLocalResourceGroup: azureLocalResourceGroup
    hostSubnetResourceId: hostSubnetResourceId
    vmName: vmName
    vmSize: vmSize
    dataDiskSizeGiB: dataDiskSizeGiB
    imageVersion: imageVersion
    adminUsername: adminUsername
    adminPassword: adminPassword
    tags: tags
    hostPlanApproved: hostPlanApproved
    bootstrapCommand: bootstrapCommand
    enableBootstrap: enableBootstrap
  }
}

output vmResourceId string = host.outputs.vmResourceId
output nicResourceId string = host.outputs.nicResourceId
output hostSubnetResourceId string = host.outputs.attachedSubnetResourceId
output privateIp string = host.outputs.privateIp
output managedIdentityPrincipalId string = host.outputs.managedIdentityPrincipalId
output registrationTarget object = host.outputs.registrationTarget
