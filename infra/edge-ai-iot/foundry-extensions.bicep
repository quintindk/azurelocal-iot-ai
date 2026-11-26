targetScope = 'resourceGroup'

@description('Existing AKS Arc connectedClusters name. This template does not create AKS.')
param clusterName string
param tenantId string = tenant().tenantId
param foundryClientId string
@minLength(1)
param foundryVersion string
@minLength(1)
param certificateVersion string
@description('Install only when preflight proves no shared certificate extension exists.')
param installCertificateManagement bool = true
@description('Documented or installed-release-verified settings. Empty bootstrap is allowed, never pass invented scheduling keys. No models are defined here.')
param verifiedFoundrySettings object = {}

@description('Cache job memory request. Tune only after inspecting the installed release and allocatable memory.')
param cacheMemoryRequest string = '4Gi'
param cacheMemoryLimit string = '8Gi'
param registryStorageSize string = '100Gi'

@allowed(['cpu-onnx', 'gpu'])
param inferenceProfile string = 'cpu-onnx'
@description('GPU runtime from the installed model catalogue. Required for a physical GPU cutover, not a claim that nested GPU works.')
param gpuRuntime string = ''
param gpuExecutionProvider string = ''
param gpuResourceName string = 'nvidia.com/gpu'
@minValue(1)
param gpuCount int = 1
param verifiedCertificateSettings object = {}

resource arc 'Microsoft.Kubernetes/connectedClusters@2024-07-01-preview' existing = {
  name: clusterName
}

resource certificates 'Microsoft.KubernetesConfiguration/extensions@2023-05-01' = if (installCertificateManagement) {
  name: 'azure-cert-manager'
  scope: arc
  properties: {
    extensionType: 'Microsoft.CertManagement'
    autoUpgradeMinorVersion: false
    version: certificateVersion
    releaseTrain: 'stable'
    scope: {
      cluster: {
        releaseNamespace: 'cert-manager'
      }
    }
    configurationSettings: union(verifiedCertificateSettings, {
      'config.enableGatewayAPI': 'true'
      'cert-manager.crds.keep': 'true'
      'trust-manager.defaultPackage.enabled': 'false'
      'trust-manager.secretTargets.enabled': 'true'
      'trust-manager.secretTargets.authorizedSecretsAll': 'true'
      'global.telemetry.logs.enabled': 'false'
      'global.telemetry.metrics.enabled': 'false'
    })
  }
}

resource foundry 'Microsoft.KubernetesConfiguration/extensions@2023-05-01' = {
  name: 'inference-operator'
  scope: arc
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    extensionType: 'Microsoft.Foundry'
    autoUpgradeMinorVersion: false
    version: foundryVersion
    releaseTrain: 'stable'
    scope: {
      cluster: {
        releaseNamespace: 'foundry-local-operator'
      }
    }
    configurationSettings: union(verifiedFoundrySettings, {
      'entraAuth.enabled': 'true'
      'entraAuth.tenantId': tenantId
      'entraAuth.clientId': foundryClientId
      'satAuth.enabled': 'true'
      'satAuth.audience': 'foundry-local'
      'guardrails.enabled': 'false'
      'evaluation.enabled': 'false'
      'api.exposure': 'internal'
      'storeModel.cacheJob.resources.requests.memory': cacheMemoryRequest
      'storeModel.cacheJob.resources.limits.memory': cacheMemoryLimit
      'model-store.registry.storage.size': registryStorageSize
    })
  }
  dependsOn: [
    certificates
  ]
}

output extensionId string = foundry.id
output principalId string = foundry.identity.principalId

// Handoff only. Apply the model using schema and scheduling keys verified against
// the installed operator. Do not invent extension settings or deploy an unverified model.
output inferenceProfileSettings object = {
  compute: inferenceProfile == 'gpu' ? 'gpu' : 'cpu'
  runtime: inferenceProfile == 'gpu' ? gpuRuntime : 'onnx-genai'
  executionProvider: inferenceProfile == 'gpu' ? gpuExecutionProvider : 'CPUExecutionProvider'
  requiredAccelerator: inferenceProfile == 'gpu' ? { name: gpuResourceName, count: gpuCount } : null
  nodeSelector: { sku: 'inference' }
  tolerations: [{ key: 'sku', operator: 'Equal', value: 'inference', effect: 'NoSchedule' }]
}
