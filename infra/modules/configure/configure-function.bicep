@description('The name of the Function App instance')
param functionAppName string

@description('The name of the CosmosDB instance')
param cosmosAccountName string

@description('The Service Bus Namespace Host Name')
param sbHostName string

@description('The Function App user-assigned identity client ID')
param userAssignedIdentityClientId string

resource functionAppInstance 'Microsoft.Web/sites@2022-09-01' existing = {
  name: functionAppName
}

resource cosmosDBInstance 'Microsoft.DocumentDB/databaseAccounts@2023-11-15' existing = {
  name: cosmosAccountName
}

var customAppSettings = {
  CosmosDbConnectionString__accountEndpoint: cosmosDBInstance.properties.documentEndpoint
  CosmosDbConnectionString__credential: 'managedidentity'
  CosmosDbConnectionString__clientId: userAssignedIdentityClientId
  SBConnectionString__fullyQualifiedNamespace: sbHostName
}

var currentAppSettings = list('${functionAppInstance.id}/config/appsettings', '2022-09-01').properties

module configureFunctionAppSettings './append-function-appsettings.bicep' = {
  name: '${functionAppName}-appendsettings'
  params: {
    functionAppName: functionAppName
    currentAppSettings: currentAppSettings
    customAppSettings: customAppSettings
  }
}
