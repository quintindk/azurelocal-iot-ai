// Link service-owned Insights components to the existing common AMPLS.
// Raw ARM exception: do not redeploy/adopt the shared scope just to add children.
targetScope = 'resourceGroup'

param privateLinkScopeName string
param resourceIds string[]

resource scope 'Microsoft.Insights/privateLinkScopes@2021-07-01-preview' existing = {
  name: privateLinkScopeName
}

resource links 'Microsoft.Insights/privateLinkScopes/scopedResources@2021-07-01-preview' = [for id in resourceIds: {
  parent: scope
  name: 'service-${uniqueString(id)}'
  properties: {
    linkedResourceId: id
  }
}]

output scopedResourceIds array = [for (id, i) in resourceIds: links[i].id]
