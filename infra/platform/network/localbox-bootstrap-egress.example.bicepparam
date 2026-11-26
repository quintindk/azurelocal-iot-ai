using './localbox-bootstrap-egress.bicep'

param firewallPolicyName = 'afwp-platform-example'
param hostSourceIp = '10.200.16.4'
// Examples only. Derive and approve the actual destination list from the release,
// registration region, existing policy and deployment stages in use.
param httpsFqdns = ['azurestackreleases.download.prss.microsoft.com', 'licensing.platform.edge.azure.com']
param httpCertificateFqdns = ['crl3.digicert.com']
