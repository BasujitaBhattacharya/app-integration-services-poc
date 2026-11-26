---
title: Service Bus Queue Configuration in API Management
description: Explains how the API Management queue_or_topic route parameter maps to Azure Service Bus.
author: Microsoft
ms.date: 2026-11-24
ms.topic: reference
keywords:
  - API Management
  - Azure Service Bus
  - queue
  - topic
  - managed identity
estimated_reading_time: 5
---

## Overview

The API Management (APIM) operation does not contain a fixed queue name. The queue or topic name is provided dynamically as the final segment of the APIM request URL.

For example:

```text
POST https://<apim-gateway>/sb-operations/demo-queue
```

In this request, `demo-queue` is the queue or topic name. It is matched by the `queue_or_topic` template parameter in the APIM operation.

## Why the portal shows queue_or_topic

The operation is configured in [configure-apim.bicep](./infra/modules/configure/configure-apim.bicep) with this URL template:

```text
/{queue_or_topic}
```

The template parameter is declared as a string:

```bicep
templateParameters: [
  {
    name: 'queue_or_topic'
    type: 'string'
  }
]
```

The braces in `/{queue_or_topic}` make this a parameterized path segment. APIM substitutes or captures the caller's value for `queue_or_topic` rather than sending a literal `{queue_or_topic}` segment to the backend.

The deployed demo operation therefore exposes this route pattern:

```text
POST /sb-operations/{queue_or_topic}
```

The template parameter is required for the operation, but it does not have a fixed value in the portal. A caller supplies the value in the request URL.

## Where the queue name comes from

The URL segment does not create or configure a queue or topic. The destination must already exist in the Service Bus namespace.

For this demo, the queue is created in [service-bus.bicep](./infra/modules/service-bus.bicep) with the fixed name `demo-queue`:

```bicep
resource sbQueue 'Microsoft.ServiceBus/namespaces/queues@2024-01-01' = {
  name: 'demo-queue'
  parent: serviceBusNamespace
  properties: {
    // Queue settings
  }
}
```

The queue name has three relevant sources in this project:

* The caller supplies `demo-queue` in the APIM request URL.
* The Service Bus Bicep module provisions a queue named `demo-queue`.
* The Logic App consumer listens on `demo-queue` in [workflow.json](./src/LogicApp/SimpleFlow/workflow.json).

## How APIM forwards the request

The APIM inbound policy reads the matched URL parameter in [apim-service-bus-policy.xml](./infra/modules/configure/apim-service-bus-policy.xml):

```xml
<set-variable name="queue_or_topic"
  value="@(context.Request.MatchedParameters[&quot;queue_or_topic&quot;])" />
```

The policy then rewrites the URI by appending `/messages`:

```xml
<rewrite-uri
  template="@(&quot;/&quot; + (string)context.Variables[&quot;queue_or_topic&quot;] + &quot;/messages&quot;)"
  copy-unmatched-params="false" />
```

For a request to `demo-queue`, the resulting backend path is:

```text
/demo-queue/messages
```

The Service Bus namespace endpoint is injected into the policy during Bicep deployment. [main.bicep](./infra/main.bicep) obtains the endpoint from the Service Bus module, and [configure-apim.bicep](./infra/modules/configure/configure-apim.bicep) replaces `{SB_ENDPOINT}` in the policy with that endpoint.

The effective request sent to Azure Service Bus is therefore:

```text
https://<service-bus-namespace>.servicebus.windows.net/demo-queue/messages
```

## Managed identity

The APIM inbound policy obtains a Service Bus access token through managed identity:

```xml
<authentication-managed-identity
  resource="https://servicebus.azure.net"
  output-token-variable-name="msi-access-token"
  ignore-error="false" />
```

The APIM system-assigned managed identity must have the **Service Bus Data Sender** role on the Service Bus namespace or an appropriate narrower scope.

The queue or topic name does not carry authentication information. It only selects the target entity in the rewritten Service Bus REST URL.

## Sending a message

Send a message to the demo queue from a shell:

```powershell
Invoke-WebRequest `
  -Uri "https://<apim-gateway>/sb-operations/demo-queue" `
  -Headers @{
    "Ocp-Apim-Subscription-Key" = "<subscription-key>"
    "Content-Type" = "application/json"
  } `
  -Method POST `
  -Body '{ "id": "1", "data": "Sending data through APIM" }'
```

Use an existing queue or topic name instead of `demo-queue` if you configure and grant APIM access to another entity.

## Queue or topic behavior

The parameter is named `queue_or_topic` because the same Service Bus REST send pattern supports both queues and topics.

* A queue is a competing-consumer destination. Each message is delivered to only one consumer.
* A topic sends a copy of each message to each matching subscription.

For the demo, the Function App and Logic App are competing consumers on `demo-queue`. Replacing the queue with a topic requires:

* Provisioning the topic and subscriptions.
* Updating the APIM policy to send to the topic name if no topic already exists.
* Updating each consumer to receive from the appropriate topic subscription.

Renaming `queue_or_topic` in the APIM URL does not provision or rename Azure Service Bus entities.

## Configuration summary

| Component | Queue or topic configuration |
|---|---|
| APIM URL template | `/{queue_or_topic}` |
| Caller request | `/sb-operations/demo-queue` |
| APIM matched parameter | `demo-queue` |
| Rewritten backend path | `/demo-queue/messages` |
| Provisioned queue | `demo-queue` |
| Logic App trigger | `demo-queue` |
| Service Bus namespace endpoint | Injected at deployment from Bicep |
