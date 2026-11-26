using './main.governed-localbox.bicep'

param computeLocation = 'southafricanorth'
param azureLocalInstanceLocation = 'westeurope'
param azureLocalResourceGroup = 'rg-localbox-arc-1'
param hostSubnetResourceId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-edge-network-san-1/providers/Microsoft.Network/virtualNetworks/vnet-edge-san-1/subnets/snet-localbox-host'
param adminUsername = 'edgeoperator'
// The non-secret fallback compiles offline and is not a usable Windows password.
// Supply the actual value through your secure deployment channel.
param adminPassword = readEnvironmentVariable('LOCALBOX_ADMIN_PASSWORD', 'replace-before-deployment')
param imageVersion = '26100.33674.261024'
param vmSize = 'Standard_E32s_v6'
param dataDiskSizeGiB = 512
param hostPlanApproved = true
