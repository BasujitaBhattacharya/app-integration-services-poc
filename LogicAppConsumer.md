---
title: Logic App Service Bus Consumer
description: Describes the Standard Logic App trigger, workflow actions, identities, Cosmos DB upsert, telemetry, and failure behavior.
author: Microsoft
ms.date: 2026-11-24
ms.topic: reference
keywords:
  - Azure Logic Apps
  - Standard Logic App
  - Service Bus trigger
  - Cosmos DB
  - managed identity
estimated_reading_time: 8
---

## Overview

The Logic App is one of two competing consumers for messages in `demo-queue`.
It is deployed as a single-tenant Standard Stateful workflow. The workflow
uses a Service Bus service-provider trigger, iterates through the trigger
output, and upserts each `contentData` item into Cosmos DB.

The workflow definition is [workflow.json](./src/LogicApp/SimpleFlow/workflow.json).

## Hosting configuration

The Logic App resource is provisioned in [logicapp.bicep](./infra/modules/logicapp.bicep).

| Setting | Demo configuration |
|---|---|
| Hosting model | Logic App Standard, single-tenant |
| Plan | WorkflowStandard `WS1` |
| Workflow kind | Stateful |
| Workflow name | `SimpleFlow` |
| Minimum elastic instances | 1 |
| Maximum elastic worker count | 20 |
| Service Bus trigger | `demo-queue` |
| Cosmos DB database | `demo-database` |
| Cosmos DB container | `demo-container` |
| Application Insights telemetry | Enabled |

The Logic App uses a dedicated runtime storage account with Azure Files not
required. The package runs from Blob Storage using the user-assigned managed
identity rather than storage account keys.

The system-assigned and user-assigned identities have separate purposes:

| Identity | Use |
|---|---|
| System-assigned | Service Bus receive and Cosmos DB data access |
| User-assigned | Runtime and deployment storage access |

## App settings

[configure-logicapp.bicep](./infra/modules/configure/configure-logicapp.bicep)
adds these connection settings:

| Setting | Value |
|---|---|
| `serviceBus_fullyQualifiedNamespace` | Service Bus namespace host name |
| `CosmosDB__accountEndpoint` | Cosmos DB document endpoint |

[connections.json](./src/LogicApp/connections.json) maps those settings to
managed-identity service-provider connections:

* `serviceBus` uses `ManagedServiceIdentity`.
* `AzureCosmosDB` uses `ManagedServiceIdentity`.

The connection configuration does not use a Service Bus connection string or
Cosmos DB key.

## Trigger

The workflow trigger is
`When_messages_are_available_in_a_queue`.

Its configuration is:

```json
"queueName": "demo-queue",
"isSessionsEnabled": false
```

The trigger:

* Receives messages from `demo-queue`.
* Uses the `serviceBus` managed-identity connection.
* Operates without sessions.
* Returns one or more messages as a trigger output array.

The workflow definition has no `conditions` configured on the trigger.

The Logic App system-assigned identity holds the
**Service Bus Data Receiver** role. The role assignment is in
[roleAssign-logicapp-service-bus.bicep](./infra/modules/configure/roleAssign-logicapp-service-bus.bicep).

## Workflow actions

The workflow has a trigger and three main action elements:

1. `Initialize_variable`
2. `For_each`
3. `Create_or_update_item`

### Initialize_variable

The action creates a workflow variable named `CustomProperty1`.

```json
"value": "@{triggerOutputs()?['body'][0].userProperties.customProperty1}"
```

This action extracts `customProperty1` from the first item in the trigger
output. The workflow also defines these tracked properties:

| Tracked property | Source |
|---|---|
| `callerTrackingId` | `triggerOutputs()['body'][0].userProperties.callerTrackingId` |
| `customProperty1` | `triggerOutputs()['body'][0].userProperties.customProperty1` |
| `DiagnosticId` | `triggerOutputs()['body'][0].userProperties['Diagnostic-Id']` |

These values come from application properties set by APIM.

### For_each

The `For_each` action iterates over:

```text
@triggerOutputs()?['body']
```

It assumes the trigger returns an array of messages or message records.
The `Create_or_update_item` action runs once for each item.

The For_each action starts only after `Initialize_variable` reports
`SUCCEEDED`.

### Create_or_update_item

The nested `Create_or_update_item` action uses the
`AzureCosmosDB` service-provider connection:

| Parameter | Value |
|---|---|
| Database | `demo-database` |
| Container | `demo-container` |
| Item | `@item()?['contentData']` |
| Operation | `CreateOrUpdateDocument` |
| Upsert | `true` |

The workflow extracts `contentData` from each trigger item and sends that
value to Cosmos DB as an upsert.

An upsert creates the item when no matching Cosmos DB item is found or updates
it according to the item's identifiers and partition key. The workflow JSON
does not perform explicit document-ID generation or field transformation.

## Cosmos DB identity and permissions

The Logic App system-assigned identity is granted the Cosmos DB Built-in Data
Contributor role by
[roleAssign-logicapp-cosmosdb.bicep](./infra/modules/configure/roleAssign-logicapp-cosmosdb.bicep).

The Cosmos DB account has local authentication disabled. The workflow authenticates
to both Service Bus and Cosmos DB using managed identity:

* Service Bus receive permission: Service Bus Data Receiver.
* Cosmos DB write permission: Cosmos DB Built-in Data Contributor.

The Cosmos DB account is serverless, uses session consistency, and has the
`demo-container` partition key set to `/myPartitionKey`.

## Processing behavior

The workflow processes a queue delivery through these stages:

1. The trigger receives one or more messages from `demo-queue`.
2. The trigger exposes the user properties as workflow expressions.
3. `Initialize_variable` captures `customProperty1`.
4. The workflow starts run-history telemetry and applies tracked properties.
5. `For_each` processes each trigger item.
6. `Create_or_update_item` upserts the item's `contentData` into Cosmos DB.
7. A successful run completes the workflow action sequence.

The workflow does not contain explicit JSON validation or JSON transformation.
It sends the received `contentData` value directly to the Cosmos DB
Create-or-Update operation.

## Handling missing or malformed content

The workflow depends on `contentData` being present and usable in the trigger
item.

If `contentData` is missing or malformed, or if the Cosmos DB action rejects
the document, the workflow action fails. The workflow JSON contains no explicit:

* `Catch` scope
* `Try-Catch-Finally` pattern
* Retry policy
* Delay or replay action
* Explicit dead-letter action

The built-in Service Bus trigger runtime and Workflow Standard retry behavior
determine how the workflow run and message delivery are recovered. Failed
workflow runs remain visible in the Logic App run history for troubleshooting.

For repeated processing failures, the Service Bus queue's delivery count and
lock behavior can eventually send the original message to
`demo-queue/$DeadLetterQueue`.

## Competing consumer behavior

The Function App and Logic App both listen to `demo-queue`.

* A queue delivery is processed by only one of the consumers.
* The queue does not fan out the message to both consumers.
* The consumer that receives the message attempts the configured processing
  path.
* The Function App validates JSON explicitly.
* The Logic App sends `contentData` directly to Cosmos DB.

Therefore, a message with a valid JSON body can be processed successfully by
either app, while an unexpected body or Cosmos DB document shape can fail in
the workflow or Function App.

## Tracing and run telemetry

The workflow is a Stateful Logic App and sends telemetry to the shared
Application Insights resource.

It stores:

* `callerTrackingId`
* `customProperty1`
* `DiagnosticId`

as tracked properties on the trigger and Cosmos DB action. The trigger uses
the first body item for these tracked properties.

The values correspond to the properties set on the Service Bus message by
APIM:

* `callerTrackingId` and `customProperty1` use the APIM request ID.
* `Diagnostic-Id` carries a valid or generated W3C trace context.

Application Insights enhanced workflow telemetry is enabled. The workflow run
history and tracked properties allow operators to correlate the trigger run
with the Cosmos DB action and other telemetry sharing the trace context.

## Run history and troubleshooting

For a workflow run in the Azure portal:

1. Open the Logic App resource.
2. Open **Workflows**.
3. Select `SimpleFlow`.
4. Open **Run history**.
5. Inspect the trigger, `Initialize_variable`, `For_each`, and
   `Create_or_update_item` action outputs.
6. Compare `callerTrackingId`, `customProperty1`, or `DiagnosticId` with
   APIM and Function App telemetry.

The run history shows whether:

* The Service Bus trigger received the message.
* The variable action extracted the custom property.
* The For_each action iterated over the expected items.
* Cosmos DB accepted or rejected the upsert.

## Outcome summary

| Step | Result |
|---|---|
| Trigger receives a message | A stateful workflow run starts |
| Trigger properties are available | The workflow captures tracing properties |
| For_each finds trigger items | Each item reaches the Cosmos DB action |
| Cosmos DB action succeeds | The item is created or updated |
| Cosmos DB action or workflow data fails | The run fails and run-history details show the action error |
| Processing repeatedly fails | The queue delivery can eventually reach `demo-queue/$DeadLetterQueue` |
