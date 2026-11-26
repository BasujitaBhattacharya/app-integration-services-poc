---
title: Business Scenario and Functional Design
description: Maps the API Management, Service Bus, Function App, Logic App, and Cosmos DB architecture to a business use case.
author: Microsoft
ms.date: 2026-11-24
ms.topic: concept
keywords:
  - business scenario
  - functional design
  - API Management
  - Service Bus
  - Azure Functions
  - Logic Apps
  - Cosmos DB
estimated_reading_time: 12
---

## Suggested business scenario

### Operational request intake

A person or partner submits an operational request through a controlled
digital channel. The organization wants to receive the request reliably,
store it for processing, and record the processed result without making the
sender wait for all downstream processing to complete.

Examples of the same pattern include:

* A claim or case update
* A partner-supplied operational record
* A customer service request
* A status or data submission
* A system event that must be processed asynchronously

For this training architecture, the request is a JSON document containing
fields such as a date, request identifier, and description:

```json
{
  "date": "2026-04-11",
  "id": "1",
  "data": "Request submitted for processing"
}
```

The business outcome is that the organization has an authenticated request
channel, the request is safely queued, a processing service writes the final
record to Cosmos DB, and operations teams can trace or investigate failures.

## Executive summary

The solution has five main business responsibilities:

1. Accept a submitted request.
2. Securely forward it to a temporary business processing queue.
3. Process the request through one of two available automation options.
4. Store the accepted record in a shared operational data store.
5. Capture trace and run information for service visibility.

The business can continue to receive requests even when downstream processing
is busy or temporarily unavailable. API Management and Service Bus provide
buffering between the sender and the processors.

## Business actors

| Actor | Responsibility |
|---|---|
| Request submitter | Sends a JSON request through the APIM HTTPS endpoint |
| API operations team | Manages subscriptions, APIM configuration, and API security |
| Service Bus operations team | Monitors queue health and the dead-letter queue |
| Processing teams | Operate the Function App or Logic App consumer |
| Data operations team | Reviews and manages records in Cosmos DB |
| Application operations team | Uses Application Insights and run history to investigate errors |

## Business process flow

```text
Request submitter
  -> APIM controlled intake
  -> Service Bus queue
  -> Function App or Logic App
  -> Cosmos DB operational record
  -> Application Insights and run history
```

The Function App and Logic App are competing consumers. One copy of a queue
message is delivered to one of them, not both. If the business requires every
submitted request to be processed by both applications, the design should use
a Service Bus topic with separate subscriptions instead of a single queue.

## Functional design by Azure component

### API Management

**Business purpose**

API Management is the controlled front door for the submission process.

**What it does for the business**

* Publishes a documented HTTP API for approved submitters.
* Requires an API subscription key.
* Controls the public API route instead of exposing the Service Bus service directly.
* Converts an HTTPS submission into a Service Bus send operation.
* Adds correlation identifiers to help operations trace each request.

**Functional design**

| Item | Design |
|---|---|
| External interface | HTTPS POST to `/sb-operations/{queue_or_topic}` |
| Request format | JSON object |
| Request authentication | APIM subscription key |
| Backend authentication | APIM system-assigned managed identity |
| Queue selection | The final URL segment supplies the queue or topic name |
| Processing style | Asynchronous handoff to Service Bus |
| Error behavior | Policy errors return an HTTP 500 JSON response |

**Business control**

Callers do not receive or manage Service Bus credentials. The organization
can change backend routing or security policy without giving senders direct
access to the broker.

**HTTPS and certificate requirements**

The current API configuration allows HTTPS only:

```bicep
protocols: [
  'https'
]
```

This configuration does not mean that business users need to provide a
certificate. HTTPS has separate server-authentication and client-authentication
options.

For the current demo, APIM can use its default gateway hostname, for example:

```text
https://<apim-name>.azure-api.net
```

Microsoft manages the TLS certificate for this default hostname. The submitter
uses the standard HTTPS trust process: it resolves the APIM DNS name and
validates the certificate against the trusted public certificate authorities
installed on the client.

If the organization uses a business hostname such as
`https://api.company.com` instead, the APIM service needs a custom-domain
gateway configuration. A public, trusted certificate must cover the custom
hostname. For a PFX certificate uploaded to APIM, the organization typically
needs:

* A certificate whose subject or subject alternative name covers the gateway
  hostname.
* A valid certificate chain.
* A private key.
* A PFX/PKCS12 file.
* The PFX password used by the certificate issuer or export process.
* A renewal and rotation owner.

The certificate can be uploaded to APIM or stored in Azure Key Vault and
referenced by APIM, depending on the selected APIM custom-domain option.
Managed custom-domain certificates may also be available for the applicable
APIM tier and configuration.

The default demo does not require the submitter to install or present a client
certificate. A subscription key provides application access. Mutual TLS is a
separate, optional design where APIM requires and validates a caller certificate
in addition to HTTPS and subscription authorization.

The certificate protects transport between the submitter and APIM. It does not
replace APIM subscription authorization or the managed identity used between
APIM and Azure Service Bus.

### Azure Service Bus

**Business purpose**

Service Bus acts as a temporary, reliable inbox for accepted requests.

**What it does for the business**

* Buffers requests during processor or downstream outages.
* Separates request acceptance from processing.
* Supports independent scaling of processors.
* Keeps failed messages available for retry or dead-letter review.

**Functional design**

| Item | Demo design |
|---|---|
| Queue | `demo-queue` |
| Delivery model | Competing consumers |
| Lock duration | 30 seconds |
| Maximum deliveries | 10 |
| Message TTL | 14 days |
| Expired-message behavior | Discarded because expiration dead-lettering is disabled |
| Consumer pattern | Function App or Logic App receives a copy |

**Business control**

A submitter receives acceptance by the broker, not confirmation that downstream
processing has completed. Processing status must be observed through Cosmos DB,
Application Insights, or a separate response workflow.

### Function App

**Business purpose**

The Function App provides code-based processing for an operational submission.

**What it does for the business**

* Receives a queue message.
* Validates that the message body is JSON.
* Reads request and correlation properties.
* Records processing telemetry.
* Writes valid JSON to the Cosmos DB container.

**Functional design**

| Item | Design |
|---|---|
| Processing style | Code-first .NET 8 isolated Azure Function |
| Hosting | Flex Consumption |
| Trigger | `demo-queue` |
| Validation | JSON body parsing |
| Cosmos DB action | Output binding to `demo-database/demo-container` |
| Authentication | Managed identities |
| Telemetry | Application Insights request, log, and dependency information |

**Business control**

Invalid JSON is treated as a processing failure rather than a successfully
stored business record. The Azure Functions trigger infrastructure does not
complete a failed message, allowing retry or eventual dead-letter handling.

### Logic App

**Business purpose**

The Logic App provides low-code workflow processing for the same operational
submission.

**What it does for the business**

* Receives available queue messages.
* Tracks correlation properties.
* Iterates through message records.
* Upserts `contentData` into Cosmos DB.
* Keeps a stateful run history for operations.

**Functional design**

| Item | Design |
|---|---|
| Processing style | Stateful Standard Logic App |
| Workflow | `SimpleFlow` |
| Trigger | `When_messages_are_available_in_a_queue` |
| Queue | `demo-queue` |
| Processing action | Cosmos DB Create-or-Update |
| Write operation | Upsert |
| Authentication | Managed identities |
| Auditability | State and tracked properties in run history |

**Business control**

The workflow currently has no explicit JSON validation or custom error action.
If `contentData` is missing or Cosmos DB rejects the item, the workflow run
fails and appears in run history. Operations teams can determine the failure
from the failed action.

### Cosmos DB

**Business purpose**

Cosmos DB stores the processed operational record.

**What it does for the business**

* Provides durable storage for request data.
* Supports serverless operation for this demonstration.
* Separates the stored data from the temporary queue.
* Enables later review, reporting, or integration.

**Functional design**

| Item | Demo design |
|---|---|
| Database | `demo-database` |
| Container | `demo-container` |
| Consistency | Session |
| Capacity | Serverless |
| Partition key | `/myPartitionKey` |
| Local authentication | Disabled |
| Primary writers | Function App and Logic App |

**Business control**

Cosmos DB is the final operational store in this architecture, but the queue
does not guarantee that both processors will write the same record. The current
demo uses one queue delivery and therefore competing processing, not fan-out.

For a production business process, the organization should define:

* A required business identifier.
* A stable partition key.
* A duplicate and upsert policy.
* A retention and archive policy.
* Who owns correcting or reprocessing records.

### Application Insights

**Business purpose**

Application Insights provides a shared view of request processing and failures.

**What it does for the business**

* Records APIM requests.
* Correlates each submission through W3C trace values.
* Records Function App request, trace, and dependency information.
* Records Logic App trigger and action state.
* Helps operations identify which consumer processed a message.

**Functional design**

| Item | Design |
|---|---|
| Shared resource | Used by APIM, Function App, and Logic App |
| Correlation fields | `traceparent`, `Diagnostic-Id`, `callerTrackingId`, `customProperty1` |
| APIM sampling | 100 percent |
| Function sampling | Application Insights sampling disabled |
| Queue broker visibility | Broker itself may not appear as a separate Application Map node |

**Business control**

The correlation identifier is not a business approval or status value. It is
an operations identifier that links telemetry. Business status must come from
an application record, workflow state, or explicit status field.

### Storage accounts

**Business purpose**

The storage accounts support runtime and deployment operations for the Function
App and Logic App.

**What they do for the business**

* Store application deployment packages.
* Support runtime queues and tables.
* Enforce identity-based access for the application hosts.

**Business boundary**

These storage accounts are implementation infrastructure. They are not the
final business record store. The submitted record is stored in Cosmos DB.

### Azure identities and role assignments

**Business purpose**

Managed identity prevents applications and the integration gateway from
embedding or sharing persistent service credentials.

**Functional responsibilities**

| Component identity | Permission |
|---|---|
| APIM system-assigned identity | Service Bus Data Sender |
| Function App system-assigned identity | Service Bus Data Receiver |
| Logic App system-assigned identity | Service Bus Data Receiver and Cosmos DB Data Contributor |
| Function App user-assigned identity | Cosmos DB Data Contributor and storage access |
| Deploying user | Service Bus and Cosmos DB inspection or deployment access where assigned |

The system does not grant the external requester access to Azure Service Bus
or Cosmos DB. Each component only receives the Azure role required for its
current integration role.

## Step-by-step happy path

### Step 1: Submit the request

A user or partner sends an HTTPS POST containing a JSON request.

**Business meaning**

The organization receives a request and expects an authenticated, controlled
submission channel.

**System result**

The request arrives at APIM and is subject to API subscription validation.

### Step 2: APIM identifies the target

APIM matches the `/sb-operations/{queue_or_topic}` route and captures the
queue or topic name from the URL.

**Business meaning**

The gateway applies the organization's routing and integration policy without
exposing Service Bus to the caller.

**System result**

For this demonstration, the target is `demo-queue`.

### Step 3: APIM authenticates to Service Bus

APIM requests a Service Bus token using its managed identity. It replaces the
caller-facing authorization context with the backend token.

**Business meaning**

The organization keeps Service Bus credentials in Azure and does not distribute
them to request submitters.

**System result**

APIM is authorized to send the message because it has the Service Bus Data
Sender role.

### Step 4: APIM adds tracing information

APIM:

* Uses a valid caller `traceparent` if supplied.
* Generates a W3C trace value when one is missing or invalid.
* Creates `callerTrackingId` and `customProperty1` from its request ID.
* Stores `Diagnostic-Id` as a Service Bus application property.

**Business meaning**

Operations teams can trace the submission from the front door through queue
processing and downstream storage.

**System result**

The queue message carries operational correlation information in addition to
the JSON business body.

### Step 5: APIM sends the message

APIM changes the request method to POST and rewrites the backend path to:

```text
/demo-queue/messages
```

**Business meaning**

The request is handed to the organization's reliable temporary inbox.

**System result**

Service Bus stores the message in `demo-queue`.

### Step 6: One competing consumer receives the message

The queue makes the message available to the Function App or Logic App.
The consumer takes a peek lock for processing.

**Business meaning**

The organization can scale or operate different processing services without
blocking the submitter.

**System result**

Only one consumer receives this delivery copy.

### Step 7A: The Function App processes the message

The Function App:

1. Reads the message body.
2. Reads the correlation properties.
3. Starts an Application Insights request operation.
4. Validates the body as JSON.
5. Returns valid JSON to the Cosmos DB output binding.
6. Tracks processing telemetry.

**Business meaning**

The request is validated and passed to the operational store.

**System result**

A valid JSON item is written to `demo-database/demo-container`, provided the
Cosmos DB write succeeds.

### Step 7B: The Logic App processes the message

The Logic App:

1. Starts a stateful workflow run.
2. Captures correlation properties.
3. Iterates through the trigger message items.
4. Reads `contentData` from each item.
5. Performs an upsert to `demo-database/demo-container`.

**Business meaning**

The request is processed through a low-code, auditable workflow.

**System result**

The Cosmos DB action creates or updates the applicable item.

### Step 8: Cosmos DB stores the record

The successful consumer writes the operational item to the Cosmos DB container.

**Business meaning**

The organization has a final record that can be reviewed or used by downstream
applications.

**System result**

The consumer completes the Service Bus message and it is removed from
`demo-queue`.

### Step 9: Operations teams confirm the outcome

Teams can verify:

* APIM telemetry for request arrival.
* Service Bus queue metrics and dead-letter status.
* Function App logs or Cosmos DB output.
* Logic App run history or Cosmos DB upsert.
* Application Insights using the trace or tracking identifier.

**Business meaning**

The organization can confirm processing, identify ownership, and investigate
exceptions.

## Exception path

### Invalid request body

If the Function App receives a body that is not valid JSON:

1. The function records an error.
2. It marks the request operation unsuccessful.
3. It throws an exception.
4. The trigger infrastructure does not complete the message.
5. The message becomes available for redelivery.
6. After repeated deliveries reach 10, Service Bus moves it to the DLQ.

The Logic App does not perform equivalent JSON validation, so it may attempt
the Cosmos DB action and fail later if the message structure is unsuitable.

### Consumer unavailable

If neither processor is available or processing is slow:

* Service Bus retains the message.
* The peek lock prevents duplicate delivery during an active receive.
* The message becomes eligible again if a lock expires or processing fails.

The 14-day message TTL limits how long an unprocessed message remains in the
queue. Expired messages are discarded because dead-lettering on expiration is
disabled.

### Cosmos DB write failure

If either processor cannot write to Cosmos DB:

* The processing run fails.
* The queue message is not successfully completed.
* Retrying or lock expiration may cause redelivery.
* Repeated failures can place the message in the dead-letter queue.

### Dead-letter review

An operator:

1. Opens `demo-queue/$DeadLetterQueue`.
2. Reviews the message body and application properties.
3. Uses `callerTrackingId`, `customProperty1`, or `Diagnostic-Id` to find
   related telemetry.
4. Fixes or confirms the underlying issue.
5. Resubmits a corrected message or moves it back for replay.
6. Completes or deletes the dead-lettered message after action.

## Business rules

The current demonstration implements these rules:

* Each submitted JSON request is sent through APIM.
* APIM uses one queue or topic parameter for the backend destination.
* The destination queue or topic must already exist.
* APIM authenticates to Service Bus using managed identity.
* One queue consumer processes each delivery.
* The Function App validates JSON.
* The Function App writes valid JSON through a Cosmos DB output binding.
* The Logic App performs an upsert using `contentData`.
* The final data store is Cosmos DB.
* Failed processing can lead to redelivery and dead-lettering.
* Processing and correlation status are recorded in telemetry.

## Demo limitations

This is a demonstration architecture, not a complete production business
workflow.

The following items should be decided for a production design:

* The concrete business data contract.
* Whether a queue or topic should be used.
* Whether Function App and Logic App are alternative processors or should both
  process every message.
* The document identifier and partition key strategy.
* Idempotency rules for duplicate submissions.
* Retention and archive requirements.
* Maximum retry time and retry policy.
* Whether expired messages should move to the DLQ.
* Customer or submitter status response.
* Dead-letter ownership and service-level objectives.
* Input validation beyond valid JSON.
* Authorization and role rules for API subscribers.

## Short explanation for a business meeting

Use this concise explanation:

> A user submits a JSON request to one controlled API. API Management validates
> the API subscription and sends the request to Azure Service Bus. Service Bus
> acts as a reliable inbox, separating submission from processing. The request
> is processed by one of two available processors: a code-based Function App
> or a low-code Logic App. The processed record is stored in Cosmos DB.
> Application Insights and Logic App run history provide trace and operational
> visibility. If processing fails repeatedly, Service Bus retains the message
> in a dead-letter queue for review.

This is an asynchronous, resilient integration pattern. The sender knows that
the API accepted the submission, while downstream processing is independently
processed and can be monitored or retried.
