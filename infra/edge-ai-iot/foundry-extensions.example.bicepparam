using './foundry-extensions.bicep'

param clusterName = 'aks-edge-weu-1'
param foundryClientId = '00000000-0000-0000-0000-000000000001'
// These are not deployment versions. Query availability for the target cluster.
param foundryVersion = 'replace-with-exact-available-version'
param certificateVersion = 'replace-with-exact-available-version'
param inferenceProfile = 'cpu-onnx'
