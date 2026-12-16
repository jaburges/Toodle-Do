targetScope = 'subscription'

@minLength(1)
@maxLength(40)
param environmentName string
param location string

resource group 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-${environmentName}'
  location: location
  tags: {
    'azd-env-name': environmentName
  }
}

module website './website.bicep' = {
  scope: group
  name: '${environmentName}-web'
  params: {
    name: 'swa-${environmentName}'
    location: location
    environmentName: environmentName
  }
}

output AZURE_RESOURCE_GROUP string = group.name
output SERVICE_WEB_NAME string = website.outputs.name
output SERVICE_WEB_ENDPOINT_URL string = website.outputs.url
