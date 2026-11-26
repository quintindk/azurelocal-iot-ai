using './p2s.bicep'

// Replace with the target tenant and the authorised Azure VPN Client audience.
param authenticationMode = 'Entra'
param entraTenantId = '00000000-0000-0000-0000-000000000000'
param vpnClientAudience = '00000000-0000-0000-0000-000000000001'
