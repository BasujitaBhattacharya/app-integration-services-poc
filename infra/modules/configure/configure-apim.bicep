@description('The name of the API Management service instance')
param apimServiceName string

@description('The Service Bus Namespace Endpoint')
param sbEndpoint string

@description('Name of the shared Application Insights resource')
param applicationInsightsName string

resource apimInstance 'Microsoft.ApiManagement/service@2023-09-01-preview' existing = {
  name: apimServiceName
}

resource applicationInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: applicationInsightsName
}

resource telemetryPublisher 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(applicationInsights.id, apimInstance.id, '3913510d-42f4-4e42-8a64-420c390055eb')
  scope: applicationInsights
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '3913510d-42f4-4e42-8a64-420c390055eb')
    principalId: apimInstance.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource applicationInsightsLogger 'Microsoft.ApiManagement/service/loggers@2023-09-01-preview' = {
  name: 'applicationinsights'
  parent: apimInstance
  properties: {
    loggerType: 'applicationInsights'
    resourceId: applicationInsights.id
    credentials: {
      connectionString: applicationInsights.properties.ConnectionString
    }
  }
  dependsOn: [
    telemetryPublisher
  ]
}

resource applicationInsightsDiagnostic 'Microsoft.ApiManagement/service/diagnostics@2023-09-01-preview' = {
  name: 'applicationinsights'
  parent: apimInstance
  properties: {
    loggerId: applicationInsightsLogger.id
    alwaysLog: 'allErrors'
    httpCorrelationProtocol: 'W3C'
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
  }
}

resource api 'Microsoft.ApiManagement/service/apis@2023-09-01-preview' = {
  name: 'service-bus-operations'
  parent: apimInstance
  properties: {
    displayName: 'Service Bus Operations'
    path: 'sb-operations'
    apiType: 'http'
    protocols: [
      'https'
    ]
    subscriptionRequired: true
  }
}

resource apiOperation 'Microsoft.ApiManagement/service/apis/operations@2023-09-01-preview' = {
  name: 'send-message'
  parent: api
  properties:{
    displayName: 'Send Message'
    method: 'POST'
    urlTemplate: '/{queue_or_topic}'
    templateParameters: [
      {
        name: 'queue_or_topic'
        type: 'string'
      }
    ]
  }
}

resource operationPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2023-09-01-preview' = {
  name:'policy'
  parent: apiOperation
  properties: {
    format: 'rawxml'
    value: replace(loadTextContent('./apim-service-bus-policy.xml'), '{SB_ENDPOINT}', sbEndpoint)
  }
}
