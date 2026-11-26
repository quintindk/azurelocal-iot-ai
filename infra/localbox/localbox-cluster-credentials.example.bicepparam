using './localbox-cluster-credentials.bicep'

param clusterName = 'edge-cluster'
param vaultName = 'kv-localbox-example'
// Only the examples use fallbacks. Remove them in live parameters so missing input fails.
param localCredential = readEnvironmentVariable('LOCALBOX_NODE_CREDENTIAL_B64', 'offline-only')
param lcmCredential = readEnvironmentVariable('LOCALBOX_LCM_CREDENTIAL_B64', 'offline-only')
