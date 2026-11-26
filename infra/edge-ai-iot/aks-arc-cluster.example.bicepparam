using './aks-arc-cluster.bicep'

param location = 'westeurope'
param customLocationId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-localbox-arc-1/providers/Microsoft.ExtendedLocation/customLocations/cl-edge-example'
param logicalNetworkId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-localbox-arc-1/providers/Microsoft.AzureStackHCI/logicalNetworks/lnet-edge-example'
param adminGroupObjectIds = ['00000000-0000-0000-0000-000000000001']
// Replace with a supported cluster version and a real operator public key.
param kubernetesVersion = '1.32.0'
param sshPublicKey = 'replace-with-operator-ssh-public-key'
param sshAuthorisedIpRanges = '10.200.16.0/24'
param controlPlaneIp = '10.200.32.10'
param podCidr = '10.200.64.0/18'
