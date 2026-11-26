@description('The Function App user-assigned identity principal ID')
param userAssignedIdentityPrincipalId string

@description('The name of the Cosmos DB account')
param cosmosAccountName string

@description('The principal ID of the deploying user')
param deployerPrincipalId string = ''

resource cosmosDBAccount 'Microsoft.DocumentDB/databaseAccounts@2023-11-15' existing = {
  name: cosmosAccountName
}

resource cosmosRoleAssignment 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2023-11-15' = {
  name: guid(cosmosDBAccount.id, userAssignedIdentityPrincipalId, '00000000-0000-0000-0000-000000000002')
  parent: cosmosDBAccount
  properties: {
    roleDefinitionId: '${cosmosDBAccount.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002'
    principalId: userAssignedIdentityPrincipalId
    scope: cosmosDBAccount.id
  }
}

resource deployerCosmosRoleAssignment 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2023-11-15' = if (!empty(deployerPrincipalId)) {
  name: guid(cosmosDBAccount.id, deployerPrincipalId, '00000000-0000-0000-0000-000000000002')
  parent: cosmosDBAccount
  properties: {
    roleDefinitionId: '${cosmosDBAccount.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002'
    principalId: deployerPrincipalId
    scope: cosmosDBAccount.id
  }
}
