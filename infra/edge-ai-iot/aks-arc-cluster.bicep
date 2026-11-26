targetScope = 'resourceGroup'

param location string = 'westeurope'
param clusterName string = 'aks-edge-weu-1'
param customLocationId string
param logicalNetworkId string
@minLength(1)
param adminGroupObjectIds array
param tenantId string = tenant().tenantId
@minLength(1)
param kubernetesVersion string
@minLength(1)
param sshPublicKey string
param sshAuthorisedIpRanges string
param controlPlaneIp string
param podCidr string
param controlPlaneVmSize string = 'Standard_A4_v2'
param workloadVmSize string = 'Standard_D8s_v3'
@minValue(1)
@maxValue(3)
param workloadNodeCount int = 1
param inferenceVmSize string = 'Standard_D8s_v3'
param tags object = {
  project: 'edge'
  environment: 'nested-evaluation'
  component: 'aks'
}

// Use the existing AKS workload logical network from this custom location.
// Do not redeploy InfraLNET, the vSwitch, NAT or any shared networking here.
// This is AKS Arc, not Microsoft.ContainerService/managedClusters.
// OIDC/workload identity live on connectedClusters and must be set at creation.
resource connected 'Microsoft.Kubernetes/connectedClusters@2026-05-01' = {
  name: clusterName
  location: location
  kind: 'ProvisionedCluster'
  identity: { type: 'SystemAssigned' }
  tags: tags
  properties: {
    agentPublicKeyCertificate: ''
    aadProfile: {
      tenantID: tenantId
      adminGroupObjectIDs: adminGroupObjectIds
      enableAzureRBAC: false
    }
    arcAgentProfile: { agentAutoUpgrade: 'Enabled' }
    oidcIssuerProfile: { enabled: true }
    securityProfile: { workloadIdentity: { enabled: true } }
  }
}

// 2024-01-01 is the live registered stable API. The newer 2026-04 preview
// adds features not needed by this CPU-only candidate.
resource provisioned 'Microsoft.HybridContainerService/provisionedClusterInstances@2024-01-01' = {
  scope: connected
  name: 'default'
  extendedLocation: { name: customLocationId, type: 'CustomLocation' }
  properties: {
    kubernetesVersion: kubernetesVersion
    controlPlane: {
      count: 1
      vmSize: controlPlaneVmSize
      controlPlaneEndpoint: { hostIP: controlPlaneIp }
    }
    cloudProviderProfile: { infraNetworkProfile: { vnetSubnetIds: [logicalNetworkId] } }
    linuxProfile: { ssh: { publicKeys: [{ keyData: sshPublicKey }] } }
    clusterVMAccessProfile: { authorizedIPRanges: sshAuthorisedIpRanges }
    networkProfile: {
      networkPolicy: 'calico'
      podCidr: podCidr
      loadBalancerProfile: { count: 0 }
    }
    agentPoolProfiles: [
      {
        name: 'workload'
        count: workloadNodeCount
        vmSize: workloadVmSize
        osType: 'Linux'
        osSKU: 'CBLMariner'
        enableAutoScaling: false
        maxPods: 110
        nodeLabels: { sku: 'workload' }
        nodeTaints: []
      }
      {
        name: 'inference'
        count: 1
        vmSize: inferenceVmSize
        osType: 'Linux'
        osSKU: 'CBLMariner'
        enableAutoScaling: false
        maxPods: 110
        nodeLabels: { sku: 'inference' }
        nodeTaints: ['sku=inference:NoSchedule']
      }
    ]
    storageProfile: {
      smbCsiDriver: { enabled: true }
      nfsCsiDriver: { enabled: true }
    }
  }
}

output connectedClusterId string = connected.id
output logicalNetworkResourceId string = logicalNetworkId
output provisionedClusterId string = provisioned.id
output placement object = {
  application: { nodeSelector: { sku: 'workload' }, tolerations: [] }
  inference: {
    nodeSelector: { sku: 'inference' }
    tolerations: [{ key: 'sku', operator: 'Equal', value: 'inference', effect: 'NoSchedule' }]
  }
  platform: { nodeSelector: { sku: 'workload' } }
}
