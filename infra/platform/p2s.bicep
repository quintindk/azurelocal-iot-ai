targetScope = 'resourceGroup'

// ---------------------------------------------------------------------------
// Parameters
// ---------------------------------------------------------------------------

@description('Azure region for the P2S resources. Must match the hub region.')
param location string = 'southafricanorth'

@description('Name of the existing Virtual Hub (output virtualHubName of connectivity.bicep).')
param hubName string = 'vhub-platform-san-1'

@description('Name of the VPN Server Configuration (holds the authentication and protocol settings).')
param vpnServerConfigurationName string = 'vsc-p2s-entra-san-1'

@description('Name of the P2S (User VPN) gateway attached to the hub.')
param p2sGatewayName string = 'vpngw-p2s-san-1'

@description('VPN client pool. Check against LZ, client LAN, Docker/WSL and other VPN routes before deployment. Do not assume the retained lab pool is free on every client.')
param vpnClientAddressPoolPrefixes string[] = [
  '10.200.12.0/24'
]

@description('DNS servers pushed to VPN clients. The central DNS Private Resolver inbound IP so privatelink.* names resolve over the tunnel.')
param customDnsServers string[] = [
  '10.200.8.4'
]

@description('Scale unit (throughput) of the P2S gateway. 1 is the minimum / cheapest.')
@minValue(1)
param vpnGatewayScaleUnit int = 1

// --- Authentication: Entra by default, certificate-only when approved ---

@allowed(['Entra', 'Certificate', 'EntraAndCertificate'])
@description('Select the approved VPN authentication mode. Certificate modes require approved VPN client root certificates.')
param authenticationMode string = 'Entra'

@description('Entra tenant (directory) ID required when Entra authentication is enabled.')
param entraTenantId string = ''

@description('Microsoft-registered Azure VPN Client application ID or approved custom audience. Required when Entra authentication is enabled.')
param vpnClientAudience string = ''

// --- Certificate authentication (native OpenVPN CLI on Linux) ---

@description('Public root CA certificates for VPN client authentication. publicCertData is base64 DER (one line, no PEM markers). Issue client keys out of band.')
param vpnClientRootCertificates array = []

@description('Revoked VPN client certificates, each with name and thumbprint. Preserve existing revocations on redeploy.')
param vpnClientRevokedCertificates array = []

@description('Tags applied to every resource.')
param tags object = {
  purpose: 'governed-edge'
}

// ---------------------------------------------------------------------------
// Derived Entra values (issuer keeps the trailing slash; tenant URL must NOT)
// ---------------------------------------------------------------------------

var aadIssuer = 'https://sts.windows.net/${entraTenantId}/'
#disable-next-line no-hardcoded-env-urls
var aadTenant = 'https://login.microsoftonline.com/${entraTenantId}'

var useEntra = authenticationMode != 'Certificate'
var useCertificate = authenticationMode != 'Entra'
var vpnAuthenticationTypes = concat(useEntra ? ['AAD'] : [], useCertificate ? ['Certificate'] : [])

resource hub 'Microsoft.Network/virtualHubs@2024-05-01' existing = {
  name: hubName
}

// ---------------------------------------------------------------------------
// VPN Server Configuration (AVM) - OpenVPN
// ---------------------------------------------------------------------------

module vpnServerConfiguration 'br/public:avm/res/network/vpn-server-configuration:0.2.0' = {
  name: 'deploy-vpn-server-config'
  params: {
    name: vpnServerConfigurationName
    location: location
    tags: tags
    vpnAuthenticationTypes: vpnAuthenticationTypes
    vpnProtocols: [
      'OpenVPN'
    ]
    aadAudience: useEntra ? vpnClientAudience : null
    aadIssuer: useEntra ? aadIssuer : null
    aadTenant: useEntra ? aadTenant : null
    vpnClientRootCertificates: useCertificate ? vpnClientRootCertificates : []
    vpnClientRevokedCertificates: useCertificate ? vpnClientRevokedCertificates : []
  }
}

// ---------------------------------------------------------------------------
// P2S (User VPN) gateway (AVM) - attached to the hub
// -----------------------------------------------------------------------------
// associatedRouteTableName = defaultRouteTable is required in a secured hub.
// propagatedRouteTableNames/propagatedLabelNames advertise the client pool into
// the hub route table so spokes learn it (see header). enableInternetSecurity is
// false for split tunnel (no default route pushed to clients).
// ---------------------------------------------------------------------------

module p2sGateway 'br/public:avm/res/network/p2s-vpn-gateway:0.1.4' = {
  name: 'deploy-p2s-gateway'
  params: {
    name: p2sGatewayName
    location: location
    tags: tags
    virtualHubResourceId: hub.id
    vpnServerConfigurationResourceId: vpnServerConfiguration.outputs.resourceId
    p2SConnectionConfigurationsName: 'p2s-connection-config'
    vpnClientAddressPoolAddressPrefixes: vpnClientAddressPoolPrefixes
    customDnsServers: customDnsServers
    vpnGatewayScaleUnit: vpnGatewayScaleUnit
    enableInternetSecurity: false
    associatedRouteTableName: 'defaultRouteTable'
    propagatedRouteTableNames: [
      'defaultRouteTable'
    ]
    propagatedLabelNames: [
      'default'
    ]
  }
}

// ---------------------------------------------------------------------------
// Outputs (feed the client runbook / profile download)
// ---------------------------------------------------------------------------

output vpnServerConfigurationResourceId string = vpnServerConfiguration.outputs.resourceId
output vpnAuthenticationTypes string[] = vpnAuthenticationTypes
output p2sGatewayResourceId string = p2sGateway.outputs.resourceId
output p2sGatewayName string = p2sGatewayName
output vpnClientAddressPoolPrefixes string[] = vpnClientAddressPoolPrefixes
output pushedDnsServers string[] = customDnsServers
