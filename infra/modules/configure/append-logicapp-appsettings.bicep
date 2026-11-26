@description('The name of the Logic App instance')
param logicAppName string

@secure()
param currentAppSettings object

@secure()
param customAppSettings object

resource logicAppInstance 'Microsoft.Web/sites@2024-04-01' existing = {
  name: logicAppName
}

resource appsettings 'Microsoft.Web/sites/config@2024-04-01' = {
  parent: logicAppInstance
  name: 'appsettings'
  properties: union(
    {
      APP_KIND: contains(currentAppSettings, 'APP_KIND') ? currentAppSettings['APP_KIND'] : 'workflowapp'
      AzureWebJobsStorage__accountName: contains(currentAppSettings, 'AzureWebJobsStorage__accountName') ? currentAppSettings['AzureWebJobsStorage__accountName'] : ''
      AzureWebJobsStorage__credential: contains(currentAppSettings, 'AzureWebJobsStorage__credential') ? currentAppSettings['AzureWebJobsStorage__credential'] : 'managedidentity'
      AzureWebJobsStorage__clientId: contains(currentAppSettings, 'AzureWebJobsStorage__clientId') ? currentAppSettings['AzureWebJobsStorage__clientId'] : ''
      AzureWebJobsStorage__credentialType: contains(currentAppSettings, 'AzureWebJobsStorage__credentialType') ? currentAppSettings['AzureWebJobsStorage__credentialType'] : 'managedIdentity'
      AzureWebJobsStorage__managedIdentityResourceId: contains(currentAppSettings, 'AzureWebJobsStorage__managedIdentityResourceId') ? currentAppSettings['AzureWebJobsStorage__managedIdentityResourceId'] : ''
      AzureWebJobsStorage__blobServiceUri: contains(currentAppSettings, 'AzureWebJobsStorage__blobServiceUri') ? currentAppSettings['AzureWebJobsStorage__blobServiceUri'] : ''
      AzureWebJobsStorage__queueServiceUri: contains(currentAppSettings, 'AzureWebJobsStorage__queueServiceUri') ? currentAppSettings['AzureWebJobsStorage__queueServiceUri'] : ''
      AzureWebJobsStorage__tableServiceUri: contains(currentAppSettings, 'AzureWebJobsStorage__tableServiceUri') ? currentAppSettings['AzureWebJobsStorage__tableServiceUri'] : ''
      WEBSITE_RUN_FROM_PACKAGE: contains(currentAppSettings, 'WEBSITE_RUN_FROM_PACKAGE') ? currentAppSettings['WEBSITE_RUN_FROM_PACKAGE'] : '1'
      WEBSITE_RUN_FROM_PACKAGE_BLOB_MI_RESOURCE_ID: contains(currentAppSettings, 'WEBSITE_RUN_FROM_PACKAGE_BLOB_MI_RESOURCE_ID') ? currentAppSettings['WEBSITE_RUN_FROM_PACKAGE_BLOB_MI_RESOURCE_ID'] : ''
      AzureWebJobsSecretStorageType: contains(currentAppSettings, 'AzureWebJobsSecretStorageType') ? currentAppSettings['AzureWebJobsSecretStorageType'] : 'Files'
      FUNCTIONS_EXTENSION_VERSION: contains(currentAppSettings, 'FUNCTIONS_EXTENSION_VERSION') ? currentAppSettings['FUNCTIONS_EXTENSION_VERSION'] : '~4'
      FUNCTIONS_WORKER_RUNTIME: 'dotnet'
      WEBSITE_NODE_DEFAULT_VERSION: contains(currentAppSettings, 'WEBSITE_NODE_DEFAULT_VERSION') ? currentAppSettings['WEBSITE_NODE_DEFAULT_VERSION'] : '~22'
      WORKFLOWS_TENANT_ID: contains(currentAppSettings, 'WORKFLOWS_TENANT_ID') ? currentAppSettings['WORKFLOWS_TENANT_ID'] : ''
      WORKFLOWS_SUBSCRIPTION_ID: contains(currentAppSettings, 'WORKFLOWS_SUBSCRIPTION_ID') ? currentAppSettings['WORKFLOWS_SUBSCRIPTION_ID'] : ''
      WORKFLOWS_RESOURCE_GROUP_NAME: contains(currentAppSettings, 'WORKFLOWS_RESOURCE_GROUP_NAME') ? currentAppSettings['WORKFLOWS_RESOURCE_GROUP_NAME'] : ''
      WORKFLOWS_LOCATION_NAME: contains(currentAppSettings, 'WORKFLOWS_LOCATION_NAME') ? currentAppSettings['WORKFLOWS_LOCATION_NAME'] : ''
      WORKFLOWS_MANAGEMENT_BASE_URI: contains(currentAppSettings, 'WORKFLOWS_MANAGEMENT_BASE_URI') ? currentAppSettings['WORKFLOWS_MANAGEMENT_BASE_URI'] : ''
      APPLICATIONINSIGHTS_CONNECTION_STRING: contains(currentAppSettings, 'APPLICATIONINSIGHTS_CONNECTION_STRING') ? currentAppSettings['APPLICATIONINSIGHTS_CONNECTION_STRING'] : ''
      APPINSIGHTS_INSTRUMENTATIONKEY: contains(currentAppSettings, 'APPINSIGHTS_INSTRUMENTATIONKEY') ? currentAppSettings['APPINSIGHTS_INSTRUMENTATIONKEY'] : ''
    },
    customAppSettings
  )
}
