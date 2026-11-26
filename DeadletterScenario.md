---
title: Service Bus Dead-Letter Scenario
description: Explains delivery failures, redelivery, TTL, and dead-letter behavior for the demo Service Bus queue.
author: Microsoft
ms.date: 2026-11-24
ms.topic: reference
keywords:
  - Azure Service Bus
  - dead-letter queue
  - delivery count
  - message TTL
  - competing consumers
estimated_reading_time: 6
---

## Overview

The demo queue does not continuously move messages to a dead-letter queue.
A message enters the dead-letter subqueue only when it exceeds a delivery
limit or meets another broker or application dead-letter rule.

The normal and dead-lettered delivery paths are:

```text
APIM sends message
        |
        v
demo-queue
        |
        +-- Consumer completes the message
        |       |
        |       v
        |   Message is removed
        |
        +-- Processing fails or the lock expires
                |
                v
        Message becomes available for redelivery
                |
        Delivery count exceeds 10
                |
                v
demo-queue/$DeadLetterQueue
```

## Queue configuration

The `demo-queue` resource is configured in
[service-bus.bicep](./infra/modules/service-bus.bicep):

| Setting | Demo value | Effect |
|---|---|---|
| Queue name | `demo-queue` | Main queue used by APIM and the consumers |
| Lock duration | 30 seconds | A receiver has 30 seconds to complete or abandon a delivered message |
| Maximum delivery count | 10 | The broker dead-letters a message after too many deliveries |
| Default message TTL | 14 days | Messages expire unless another TTL is specified |
| Dead-letter on message expiration | Disabled | Expired messages are discarded instead of being placed in the DLQ |
| Requires duplicate detection | Disabled | Duplicate messages are not removed automatically |
| Requires sessions | Disabled | Messages are processed without a session identifier |

The deployer is assigned the Service Bus Data Receiver role, which allows
inspection of the main queue and its dead-letter subqueue.

## Normal delivery lifecycle

The APIM operation sends messages to `demo-queue`, where the Function App and
Logic App are competing consumers.

1. A consumer receives the message using a peek-lock.
2. The consumer owns the message for the configured 30-second lock duration.
3. If processing succeeds, the consumer completes the message.
4. Service Bus removes the completed message from `demo-queue`.
5. The message is not copied or moved to the DLQ.

Only one competing consumer processes a particular message. The queue does not
send a copy to both the Function App and the Logic App.

## Lock expiration and redelivery

If a consumer fails to process the message or does not renew or complete the
peek-lock before it expires, the broker makes the message available again.

The next available consumer can receive it again. Each delivery attempt
increments the delivery count:

```text
Delivery 1 fails
  -> remains in demo-queue
  -> another delivery attempt occurs

Delivery 2 fails
  -> remains in demo-queue
  -> another delivery attempt occurs

Delivery 10 exceeds the limit
  -> moved to demo-queue/$DeadLetterQueue
```

The exact retry timing depends on the receiving SDK or runtime. The queue's
`lockDuration` and `maxDeliveryCount` settings govern broker behavior, while
the receiver implementation controls retry, lock renewal, completion, and
abandonment behavior.

## Maximum delivery count behavior

The queue is configured with `maxDeliveryCount: 10`.

After repeated delivery attempts exceed this limit, Azure Service Bus moves the
message to the system-managed dead-letter subqueue:

```text
demo-queue/$DeadLetterQueue
```

The dead-letter subqueue is associated with `demo-queue`. It is not created as
a separate Azure queue resource in Bicep.

No application code in this demo explicitly moves messages to the DLQ. The
Service Bus broker performs this move after the delivery count limit is
exceeded.

## Demo invalid JSON scenario

The Function App validates the message body as JSON in
[SBtoCosmosDB.cs](./src/SBtoCosmosDB.cs).

The function:

1. Reads the message body.
2. Validates the body using `JsonDocument.Parse`.
3. Processes valid JSON and returns the body for the Cosmos DB output binding.
4. Throws `InvalidOperationException` for invalid JSON.

The C# trigger infrastructure does not complete a message when processing
throws an exception. The failed delivery remains associated with the queue,
eventually becomes available for redelivery, and reaches the DLQ after repeated
deliveries exceed the delivery count of 10.

The following message body is invalid JSON and can be used as a test:

```text
this is not JSON
```

Because the Function App and Logic App are competing consumers, a test message
can be received by either service. The Logic App workflow must be inspected
separately if it receives the message. The exact invalid-JSON DLQ route is
demonstrated reliably through the Function App consumer.

## Message TTL behavior

The queue uses a default message TTL of 14 days:

```bicep
defaultMessageTimeToLive: 'P14D'
deadLetteringOnMessageExpiration: false
```

This configuration has the following behavior:

* A message remains eligible for delivery for 14 days.
* When a message expires, it is discarded.
* The message is not copied to `demo-queue/$DeadLetterQueue`.
* `deadLetteringOnMessageExpiration: false` prevents expired-message dead-lettering.

To retain expired messages for later inspection, set:

```bicep
deadLetteringOnMessageExpiration: true
```

After that change is deployed, expired messages are moved to the DLQ instead
of being discarded.

## Other dead-letter reasons

Azure Service Bus can dead-letter a message for several reasons:

* The delivery count exceeds `maxDeliveryCount`.
* The message expires and the queue enables dead-lettering on expiration.
* The application explicitly dead-letters the message.
* A receiving application moves or forwards the message to the DLQ.
* Session or subscription-specific rules apply in configurations that use
  sessions or topics.

The current demo has no explicit application dead-letter call. It primarily
demonstrates broker-driven dead-lettering after repeated delivery failures.

## Dead-letter message contents

The DLQ copy contains the original message body and broker metadata. It also
contains dead-letter context such as:

* The original message body
* The dead-letter reason
* The dead-letter error description
* The original delivery and broker metadata
* The current delivery count
* `Diagnostic-Id`
* `callerTrackingId`
* `customProperty1`

The tracing application properties help correlate the original APIM request
with the failed processing event and the Function or Logic App telemetry.

## Inspecting the dead-letter queue

In the Azure portal:

1. Open the `demo-queue` queue.
2. Open **Dead-letter** or the dead-letter subqueue.
3. Select a message to view the body, user properties, delivery count, and
   dead-letter reason.
4. Compare `callerTrackingId` or `customProperty1` with APIM request IDs.

The deployer receiver role assignment is intended to support inspection in the
Azure portal or with a Service Bus receiver.

## Reprocessing or removing dead-lettered messages

The DLQ is a holding area. It does not automatically repair or reprocess
messages.

An operator or application must choose to:

* Fix the underlying consumer error and reprocess the message.
* Resubmit a corrected message to `demo-queue`.
* Move or forward the original message back to `demo-queue`.
* Receive and complete the dead-lettered message after manual verification.
* Delete the message if it is no longer required.

When replaying a DLQ message, generate a new message or clear or replace
dead-letter metadata as required by your replay application. Retaining the
original application properties can help preserve end-to-end correlation.

## Behavior summary

| Scenario | Result |
|---|---|
| Consumer completes the message | The message is removed from `demo-queue` |
| Consumer fails but the delivery count remains below 10 | The message can be redelivered |
| Peek-lock expires repeatedly | The message becomes available again and the delivery count can increase |
| Delivery count exceeds 10 | The broker moves the message to `demo-queue/$DeadLetterQueue` |
| Message expires with dead-lettering disabled | The message is discarded |
| Message expires with dead-lettering enabled | The broker moves the message to `demo-queue/$DeadLetterQueue` |
| Application explicitly dead-letters the message | The broker moves the message to the DLQ |
