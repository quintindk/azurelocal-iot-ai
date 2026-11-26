using './localbox-cluster-settings.bicep'

// Documentation-only addresses. Replace with the actual verified guest inventory.
param deploymentMode = 'Validate'
param clusterName = 'edge-cluster'
param vaultName = 'kv-localbox-example'
param nodes = [
  { name: 'NODE-A', ipv4Address: '192.0.2.11' }
  { name: 'NODE-B', ipv4Address: '192.0.2.12' }
  { name: 'NODE-C', ipv4Address: '192.0.2.13' }
]
param domainFqdn = 'lab.example.test'
param adouPath = 'OU=Edge,OU=AzureLocal,DC=lab,DC=example,DC=test'
param namingPrefix = 'EDGE'
param customLocationName = 'cl-localbox-example'
param managementNetwork = {
  subnetMask: '255.255.255.0'
  gateway: '192.0.2.1'
  startingAddress: '192.0.2.20'
  endingAddress: '192.0.2.30'
  dnsServers: ['192.0.2.10']
}
param networkIntents = [
  {
    name: 'ManagementCompute'
    trafficType: ['Management', 'Compute']
    adapter: ['MGMT1', 'MGMT2']
    overrideVirtualSwitchConfiguration: false
    overrideQosPolicy: false
    overrideAdapterProperty: true
    adapterPropertyOverrides: { networkDirect: 'Disabled', jumboPacket: '1514' }
  }
  {
    name: 'Storage'
    trafficType: ['Storage']
    adapter: ['STORAGEA', 'STORAGEB']
    overrideVirtualSwitchConfiguration: false
    overrideQosPolicy: false
    overrideAdapterProperty: true
    adapterPropertyOverrides: { networkDirect: 'Disabled', jumboPacket: '1514' }
  }
]
param storageNetworks = [
  {
    name: 'StorageA'
    networkAdapterName: 'STORAGEA'
    vlanId: '711'
    storageAdapterIPInfo: [
      { physicalNode: 'NODE-A', ipv4Address: '198.51.100.11', subnetMask: '255.255.255.0' }
      { physicalNode: 'NODE-B', ipv4Address: '198.51.100.12', subnetMask: '255.255.255.0' }
      { physicalNode: 'NODE-C', ipv4Address: '198.51.100.13', subnetMask: '255.255.255.0' }
    ]
  }
  {
    name: 'StorageB'
    networkAdapterName: 'STORAGEB'
    vlanId: '712'
    storageAdapterIPInfo: [
      { physicalNode: 'NODE-A', ipv4Address: '203.0.113.11', subnetMask: '255.255.255.0' }
      { physicalNode: 'NODE-B', ipv4Address: '203.0.113.12', subnetMask: '255.255.255.0' }
      { physicalNode: 'NODE-C', ipv4Address: '203.0.113.13', subnetMask: '255.255.255.0' }
    ]
  }
]
param smbClusterEncryption = true
param observability = {
  streamingDataClient: false
  euLocation: true
  episodicDataUpload: false
}
