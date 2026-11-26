using './connectivity.bicep'

param location = 'southafricanorth'
param virtualWanResourceId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-connectivity-san-1/providers/Microsoft.Network/virtualWans/vwan-platform-1'
param vhubName = 'vhub-platform-san-1'
param vhubAddressPrefix = '10.200.0.0/23'
param firewallName = 'afw-platform-san-1'
param firewallPolicyName = 'afwp-platform-san-1'
param threatIntelMode = 'Deny'
