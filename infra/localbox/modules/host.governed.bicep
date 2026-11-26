targetScope = 'resourceGroup'

@description('Approved Windows host username. No implicit reuse of old credentials.')
param adminUsername string

@secure()
@minLength(12)
@maxLength(123)
@description('Supply through an approved secure deployment channel, never a committed parameter value.')
param adminPassword string

@description('Explicit immutable marketplace image version. Never use latest.')
param imageVersion string

@allowed(['Standard_E32s_v6', 'Standard_E64s_v6'])
param vmSize string = 'Standard_E64s_v6'
@allowed([256, 512])
param dataDiskSizeGiB int = 256

param location string
param azureLocalInstanceLocation string
param azureLocalResourceGroup string
@description('Resource ID of the existing subnet for the LocalBox outer host.')
param hostSubnetResourceId string
@maxLength(15)
param vmName string = 'LocalBox-Client'
param tags object = {}

@description('Optional reviewed bootstrap command. Receives the Arc registration location and resource group as subsequent arguments. Leave empty for manual bootstrap.')
@secure()
param bootstrapCommand string = ''
@description('Set only after the reviewed bootstrap script is staged on the outer host.')
param enableBootstrap bool = false

@description('Must be resolved before apply. Does not grant approval to use current operator privileges.')
@allowed([true])
param hostPlanApproved bool

resource nic 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: '${vmName}-NIC'
  location: location
  tags: tags
  properties: {
    enableAcceleratedNetworking: true // Required by both allowed Esv6 sizes.
    enableIPForwarding: false // Routing/SNAT design is a separate approved platform step.
    ipConfigurations: [{
      name: 'ipconfig1'
      properties: {
        privateIPAllocationMethod: 'Dynamic'
        subnet: { id: hostSubnetResourceId }
      }
    }]
  }
}

resource vm 'Microsoft.Compute/virtualMachines@2025-11-01' = {
  name: vmName
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' } // No implicit role assignments.
  properties: {
    hardwareProfile: { vmSize: vmSize }
    // Explicit proposal for nested Hyper-V. Requires governance/security acceptance.
    // Never rely on the image/provider's evolving Trusted Launch defaults.
    securityProfile: {
      securityType: 'Standard'
      uefiSettings: null
    }
    storageProfile: {
      imageReference: {
        publisher: 'MicrosoftWindowsServer'
        offer: 'WindowsServer'
        sku: '2025-datacenter-g2'
        version: imageVersion
      }
      osDisk: {
        name: '${vmName}-OSDisk'
        createOption: 'FromImage'
        diskSizeGB: 1024
        caching: 'ReadWrite'
        deleteOption: 'Detach' // No automatic data deletion on VM removal.
        managedDisk: { storageAccountType: 'Premium_LRS' }
      }
      dataDisks: [for lun in range(0, 8): {
        name: '${vmName}-DataDisk_${lun}'
        createOption: 'Empty'
        lun: lun
        diskSizeGB: dataDiskSizeGiB
        caching: 'None'
        deleteOption: 'Detach'
        managedDisk: { storageAccountType: 'Premium_LRS' }
      }]
    }
    networkProfile: {
      networkInterfaces: [{
        id: nic.id
        properties: { deleteOption: 'Detach' }
      }]
    }
    osProfile: {
      computerName: vmName
      adminUsername: adminUsername
      adminPassword: adminPassword
      windowsConfiguration: {
        provisionVMAgent: true
        enableAutomaticUpdates: false // Update policy/egress must be agreed before apply.
      }
    }
    priority: 'Regular'
  }
}

output hostPlanApprovalSupplied bool = hostPlanApproved
output vmResourceId string = vm.id
output nicResourceId string = nic.id
output attachedSubnetResourceId string = hostSubnetResourceId
output privateIp string = nic.properties.ipConfigurations[0].properties.privateIPAddress
output managedIdentityPrincipalId string = vm.identity.principalId
resource bootstrap 'Microsoft.Compute/virtualMachines/extensions@2022-03-01' = if (enableBootstrap && !empty(bootstrapCommand)) {
  parent: vm
  name: 'GovernedLocalBoxBootstrap'
  location: location
  properties: {
    publisher: 'Microsoft.Compute'
    type: 'CustomScriptExtension'
    typeHandlerVersion: '1.10'
    autoUpgradeMinorVersion: false
    protectedSettings: {
      // Supply a reviewed host-local command without credentials. Use an immutable,
      // approved artifact and validate the arguments in that operator-owned script.
      commandToExecute: '${bootstrapCommand} -AzureLocalInstanceLocation "${azureLocalInstanceLocation}" -AzureLocalResourceGroup "${azureLocalResourceGroup}"'
    }
  }
}

output registrationTarget object = {
  subscriptionId: subscription().subscriptionId
  location: azureLocalInstanceLocation
  resourceGroup: azureLocalResourceGroup
}
