// Azure Local 2610 lab: service Validate then Deploy for the same three nodes.
// Adapted from the staged Azure Local ARM quickstart contract. See NOTICE.md.
targetScope = 'resourceGroup'

@minLength(1)
@maxLength(15)
param clusterName string
param vaultName string

@allowed(['Validate', 'Deploy'])
param deploymentMode string

@minLength(3)
@maxLength(3)
@description('The same three distinct Arc machine names used for the shell, paired with their verified management IPs.')
param nodes {
  name: string
  ipv4Address: string
}[]

param domainFqdn string
param adouPath string
param namingPrefix string
param customLocationName string

param managementNetwork {
  subnetMask: string
  gateway: string
  startingAddress: string
  endingAddress: string
  dnsServers: string[]
}

@minLength(2)
@description('Reviewed Network ATC intents for the actual management, compute and storage adapters.')
param networkIntents array

@minLength(2)
@description('Reviewed static storage-network definitions and addresses for all three nodes.')
param storageNetworks array

@allowed(['Express', 'InfraOnly'])
param storageConfigurationMode string = 'Express'
param smbClusterEncryption bool

@description('Explicitly approved Azure Local observability settings, separate from edge application collection.')
param observability {
  streamingDataClient: bool
  euLocation: bool
  episodicDataUpload: bool
}

var vaultUri = 'https://${vaultName}${environment().suffixes.keyvaultDns}'
var secretAliases = ['LocalAdminCredential', 'AzureStackLCMUserCredential']

resource cluster 'Microsoft.AzureStackHCI/clusters@2025-09-15-preview' existing = {
  name: clusterName
}

resource settings 'Microsoft.AzureStackHCI/clusters/deploymentSettings@2025-09-15-preview' = {
  parent: cluster
  name: 'default'
  properties: {
    deploymentMode: deploymentMode
    arcNodeResourceIds: [for node in nodes: resourceId('Microsoft.HybridCompute/machines', node.name)]
    deploymentConfiguration: {
      version: '10.0.0.0' // Schema version, not the node solution release.
      scaleUnits: [{
        deploymentData: {
          securitySettings: {
            hvciProtection: true
            drtmProtection: true
            driftControlEnforced: true
            credentialGuardEnforced: true
            smbSigningEnforced: true
            smbClusterEncryption: smbClusterEncryption
            sideChannelMitigationEnforced: true
            bitlockerBootVolume: true
            bitlockerDataVolumes: true
            wdacEnforced: true
          }
          observability: observability
          cluster: {
            name: clusterName
            witnessType: '' // Majority quorum for three nodes. No Cloud Witness.
            witnessPath: ''
            cloudAccountName: ''
            azureServiceEndpoint: ''
          }
          storage: { configurationMode: storageConfigurationMode }
          namingPrefix: namingPrefix
          domainFqdn: domainFqdn
          infrastructureNetwork: [{
            subnetMask: managementNetwork.subnetMask
            gateway: managementNetwork.gateway
            ipPools: [{
              startingAddress: managementNetwork.startingAddress
              endingAddress: managementNetwork.endingAddress
            }]
            dnsServers: managementNetwork.dnsServers
            useDhcp: false
          }]
          physicalNodes: nodes
          hostNetwork: {
            intents: networkIntents
            storageNetworks: storageNetworks
            storageConnectivitySwitchless: false
            enableStorageAutoIp: false
          }
          adouPath: adouPath
          secrets: [for alias in secretAliases: {
            secretName: '${clusterName}-${alias}'
            eceSecretName: alias
            secretLocation: '${vaultUri}/secrets/${clusterName}-${alias}'
          }]
          optionalServices: { customLocation: customLocationName }
        }
      }]
    }
  }
}
