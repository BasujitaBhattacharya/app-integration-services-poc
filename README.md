---
title: Integration using Azure Service Bus and API Management
description: Deploy and monitor an integration using Azure API Management, Service Bus, Azure Functions, and Logic Apps.
---

## Integration using Azure Service Bus and API Management

This is a sample integration app template that walks through setting up API Management policy for sending data to Azure Service Bus. The API Management uses Managed Identity to access the Service Bus REST APIs. A Function App and a Logic App (Standard) are both triggered when messages arrive in Service Bus, and they write message data to Cosmos DB. Both services authenticate to Service Bus and Cosmos DB using Managed Identity. This is a typical integration scenario leveraging APIs.

> Refer to the [App Templates](https://github.com/microsoft/App-Templates) repo Readme for more samples that are compatible with [Azure Developer CLI (azd)](https://github.com/Azure/azure-dev/)

## Architecture

Below architecture is deployed in this demonstration.

![Integration Architecture](media/s8.png)

### Data Flow

```
Client -> APIM (via Managed Identity) -> Service Bus Queue ("demo-queue")
                                              |
                               +--------------+--------------+
                               v                              v
                       Function App                    Logic App (Standard)
                    (SB trigger -> Cosmos)           (SB trigger -> Cosmos)
                               |                              |
                               +--------------+--------------+
                                              v
                                    Cosmos DB ("demo-database")
```

1. A client sends an HTTP POST to API Management.
2. APIM authenticates to Service Bus using its system-assigned managed identity and forwards the message to the `demo-queue`.
3. Both the **Function App** and **Logic App** listen on `demo-queue` as **competing consumers** - each message is processed by one or the other (not both).
4. The consumer writes the message data to Cosmos DB's `demo-database`/`demo-container`.

> **Note**: Because both services consume from the same queue, each message is delivered to only one of them. If you need both to process every message, replace the queue with a Service Bus **topic and two subscriptions**.

### Service Bus Queue API Exposure

For this architecture, the Service Bus queue is exposed indirectly through an HTTP API.

```text
Client
  -> APIM POST /sb-operations/demo-queue
  -> APIM managed identity
  -> Service Bus REST API
  -> demo-queue
```

The custom API in [configure-apim.bicep](./infra/modules/configure/configure-apim.bicep) provides an HTTP facade for sending messages to a Service Bus queue or topic. APIM does not expose the complete queue or the native Service Bus protocol.

* The public client interface is HTTP POST.
* External clients authenticate with the APIM subscription key.
* APIM authenticates to Azure Service Bus with its system-assigned managed identity.
* The queue or topic name is supplied dynamically through the `queue_or_topic` URL parameter.
* The available operation in this API is to send a message.
* Queue receiving and queue administration are not exposed through this API.

The `demo-queue` queue is provisioned behind APIM in [service-bus.bicep](./infra/modules/service-bus.bicep). It is not directly published to external HTTP clients. The complete routing configuration is described in [ServiceBusQueCOnfig.md](./ServiceBusQueCOnfig.md).

The accurate description is:

> APIM provides an HTTP API facade that accepts messages and forwards them to an Azure Service Bus queue. It does not directly publish the queue to external HTTP clients.

### Azure Services

| Service | SKU / Plan | Purpose |
|---------|-----------|---------|
| API Management | Developer | HTTP API gateway; routes requests to Service Bus |
| Service Bus | Standard | Message broker with `demo-queue` |
| Function App | Flex Consumption (FC1) | .NET 8 isolated worker; SB trigger -> Cosmos DB output |
| Logic App (Standard) | WorkflowStandard (WS1) | Stateful workflow; SB trigger -> Cosmos DB upsert |
| Application Insights | - | Shared telemetry for API Management, Function App, and Logic App |
| Storage Account | StorageV2 | Function App runtime (identity-based); Logic App runtime |
| Cosmos DB | Serverless | Document store with `demo-database` / `demo-container` |

### Technology Stack

- **Function App Runtime**: .NET 8 (LTS) with Azure Functions isolated worker model
- **Logic App**: Standard (single-tenant) with a Stateful workflow (`SimpleFlow`)
- **Infrastructure**: Bicep (Infrastructure as Code)
- **Deployment**: Azure Developer CLI (azd) or Azure CLI

The client can be simulated using curl, or any other tool that can send HTTP requests to the APIM gateway.

## Project Structure

```
+-- azure.yaml                          # azd service definitions
+-- infra/
|   +-- main.bicep                      # Top-level deployment orchestration
|   +-- main.parameters.json            # azd parameter mappings (env vars -> Bicep params)
|   +-- modules/
|       +-- apim.bicep                  # API Management
|       +-- cosmosdb.bicep              # Cosmos DB account, database, container
|       +-- function.bicep              # Function App (Flex Consumption)
|       +-- logicapp.bicep              # Logic App Standard (WS1)
|       +-- service-bus.bicep           # Service Bus namespace and queue
|       +-- telemetry.bicep             # Telemetry deployment
|       +-- vnet.bicep                  # Virtual network (not wired up; for future use)
|       +-- configure/
|           +-- configure-apim.bicep                # APIM -> SB policy
|           +-- apim-service-bus-policy.xml         # APIM request and tracing policy
|           +-- configure-function.bicep            # Function app settings (SB + Cosmos)
|           +-- configure-logicapp.bicep            # Logic App app settings (SB + Cosmos)
|           +-- append-function-appsettings.bicep   # Merge function settings
|           +-- append-logicapp-appsettings.bicep   # Merge logic app settings
|           +-- roleAssign-apim-service-bus.bicep   # APIM -> SB Data Sender
|           +-- roleAssign-function-service-bus.bicep # Function -> SB Data Receiver
|           +-- roleAssign-logicapp-service-bus.bicep # Logic App -> SB Data Receiver
|           +-- roleAssign-logicapp-cosmosdb.bicep   # Logic App -> Cosmos DB Data Contributor
+-- src/
    +-- Program.cs                      # Function App entry point
    +-- SBtoCosmosDB.cs                 # Function: SB trigger -> Cosmos output
    +-- host.json                       # Function App host configuration
    +-- SB-Integration-ComosDB.csproj   # Function App project file
    +-- LogicApp/
        +-- LogicApp.csproj             # NuGet package-based Logic App runtime
        +-- host.json                   # Logic App host config; no extension bundle
        +-- connections.json            # Service provider connections (SB + Cosmos, managed identity)
        +-- SimpleFlow/
            +-- workflow.json           # Stateful workflow definition
```

### Consumer documentation

* [Function App consumer](./FunctionAppConsumer.md) explains the .NET Service
  Bus trigger, JSON validation, Cosmos DB output binding, managed identities,
  telemetry, and failure behavior.
* [Logic App consumer](./LogicAppConsumer.md) explains the Standard Stateful
  workflow trigger, actions, managed-identity connections, Cosmos DB upsert,
  and run-history troubleshooting.
* [Business scenario and functional design](./BusinessScenarioFunctionalDesign.md)
  maps the architecture to a business use case and explains the process for
  business users.

## Identity and Security

All service-to-service communication and Logic App runtime storage use **Managed Identity**.

### Function App

The Function App runs on a **Flex Consumption (FC1)** plan with fully identity-based storage access:

- A **user-assigned managed identity** authenticates to storage for deployment packages (blob container) and runtime operations (queues, tables).
- The storage account has **shared key access disabled** (`allowSharedKeyAccess: false`).
- RBAC roles assigned: Storage Blob Data Owner, Storage Queue Data Contributor, Storage Table Data Contributor.
- The Function App's **system-assigned managed identity** holds the **Service Bus Data Receiver** role on the Service Bus namespace.

### Logic App (Standard)

The Logic App runs on a **WorkflowStandard (WS1)** plan with:

- A **system-assigned managed identity** for authenticating to Service Bus and Cosmos DB.
- RBAC roles assigned:
  - **Service Bus Data Receiver** on the Service Bus namespace.
  - **Cosmos DB Built-in Data Contributor** on the Cosmos DB account (data plane role).
- Service provider connections in `connections.json` use `ManagedServiceIdentity` authentication - no connection strings for external services.
- A **user-assigned managed identity** authenticates to runtime storage (blob, queue, table).
- The storage account has **shared key access disabled** (`allowSharedKeyAccess: false`) and has no Azure Files dependency.
- The deployed package runs from Blob Storage with `WEBSITE_RUN_FROM_PACKAGE=1` and `WEBSITE_RUN_FROM_PACKAGE_BLOB_MI_RESOURCE_ID` set to the Logic App user-assigned identity.

### API Management

- A **system-assigned managed identity** holds the **Service Bus Data Sender** role on the Service Bus namespace.
- APIM authenticates to Service Bus using `authentication-managed-identity` in the API policy.

## Monitoring

The Function App, Logic App, and API Management send new telemetry to the
Function App's Application Insights resource, `func-{name}`. The API Management
logger uses its managed identity and has the Monitoring Metrics Publisher role
on that resource. The Logic App's enhanced workflow telemetry remains enabled.
Sampling is disabled for both application hosts and set to 100% for API
Management to make the demo easier to trace; this can increase ingestion costs.

Open the shared Application Insights resource and select **Application Map** or
**Logs** to inspect telemetry after sending messages. The services are competing
queue consumers, so a given message is processed by the Function App or the
Logic App, not both.

Sharing a destination does not by itself link asynchronous operations. This
solution adds W3C and tracking context at the Service Bus boundary:

- APIM generates a valid W3C `traceparent` when the client does not send one.
- APIM sends that value as the message's `Diagnostic-Id` application property.
- APIM stamps `callerTrackingId` and `customProperty1` with the APIM request ID.
- The Function trigger reads these properties and emits correlated request and
  Service Bus receive dependency telemetry.
- The Logic App trigger and Cosmos DB action include the same tracking
  properties as tracked properties in enhanced Application Insights telemetry.

Service Bus can remain absent from the visual Application Map because Azure
Service Bus itself does not automatically emit an Application Insights node.
Its position is represented by the APIM send dependency and the correlated
Function or Logic App receive telemetry. Use Logs for the complete transaction
view.

To find a complete operation in Application Insights Logs, replace
`<TRACE_ID>` with the trace ID returned or supplied in `traceparent`:

```kusto
union requests, dependencies, traces, exceptions
| where timestamp > ago(1h)
| where operation_Id == "<TRACE_ID>"
| project timestamp, itemType, cloud_RoleName, operation_Id,
          operation_ParentId, name, message, success, resultCode,
          customDimensions
| order by timestamp asc
```

Use `callerTrackingId` or `customProperty1` to correlate runs and traces when a
client does not provide a valid W3C trace context.

### Live verification status

* Both application endpoints are running.
* The resource group contains one Application Insights resource.
* APIM and the Function share an explicit W3C operation ID in live telemetry.
* Ten normal and five isolated Logic messages drained the queue and produced
  Cosmos DB documents. Stopping the Function trigger confirmed that the Logic
  App can process isolated Service Bus messages.
* A targeted Application Insights query and workflow run-history lookup did not
  return Logic trigger/run telemetry for those isolated messages. This prevents
  the current map from showing a fully linked Logic App node. Continue with the
  Azure Logic App runtime package guidance to enable run-level App Insights
  export before presenting this as a complete end-to-end Application Map.

### APIM policy configuration and behavior

The policy is attached at the operation level to the `Send Message` operation.
The API uses the `subscriptionRequired: true` setting in
[configure-apim.bicep](./infra/modules/configure/configure-apim.bicep), so a
caller must use an APIM subscription key. The operation accepts:

```text
POST /sb-operations/{queue_or_topic}
```

The complete raw XML policy is in
[apim-service-bus-policy.xml](./infra/modules/configure/apim-service-bus-policy.xml).
During Bicep deployment,
[configure-apim.bicep](./infra/modules/configure/configure-apim.bicep) replaces
the `{SB_ENDPOINT}` placeholder in the policy with the Service Bus namespace
endpoint.

The policy contains four stages:

| Stage | Purpose |
|-------|---------|
| `inbound` | Runs before the request reaches Service Bus. It authenticates, transforms headers and body, selects the backend, and rewrites the URL |
| `backend` | Processes the request through the configured backend. This policy has no custom backend steps beyond `<base />` |
| `outbound` | Processes the Service Bus response before it returns to the caller. This policy has no custom response steps beyond `<base />` |
| `on-error` | Converts policy, authentication, routing, or backend failures into a JSON HTTP 500 response |

The `<base />` policy element inherits and runs policy statements from any
parent scope. This operation-level policy does not add custom global or API
policies, but parent policies are still evaluated through `<base />`.

#### Inbound policy sequence

The inbound stage performs the following actions in order:

1. `<base />` runs inherited policy statements.
2. `queue_or_topic` is read from `context.Request.MatchedParameters` and stored
   in a named context variable.
3. `authentication-managed-identity` requests an access token for the
   `https://servicebus.azure.net` audience. The APIM system-assigned identity
   must have the **Service Bus Data Sender** role for the target namespace.
4. The incoming `Authorization` header is replaced with the managed-identity
   token. APIM, rather than the caller, therefore authenticates to Service Bus.
5. The backend HTTP method is set to `POST`, which sends the message to the
   Service Bus REST messages endpoint.
6. `callerTrackingId` and `customProperty1` are set to
   `context.RequestId.ToString()`. These values become HTTP headers on the
   request and can be read as Service Bus application properties.
7. The policy validates the incoming W3C `traceparent` header. The valid form
   is `00-<32 hex trace ID>-<16 hex parent span ID>-<2 hex flags>`, excluding
   all-zero trace and span IDs.
   - A valid value is copied unchanged to the outgoing `traceparent` header and
     to the Service Bus `Diagnostic-Id` application property.
   - A missing or invalid value is replaced with
     `00-<APIM request ID in 32-character hex>-0000000000000000-01`. This value
     is sent as both `traceparent` and `Diagnostic-Id`.
8. The request body is parsed as a JSON object and serialized before forwarding.
   The policy currently expects an object because
   `context.Request.Body.As<JObject>` is used. JSON arrays or scalar values may
   fail in this policy.
9. `set-backend-service` changes the Service Bus host to the namespace endpoint,
   such as `https://<namespace>.servicebus.windows.net`.
10. `rewrite-uri` replaces the frontend route with
    `/<queue_or_topic>/messages` and disables unmatched parameter forwarding.

For a request to `/sb-operations/demo-queue`, the effective Service Bus REST
request is:

```text
POST https://<service-bus-namespace>.servicebus.windows.net/demo-queue/messages
Authorization: <APIM managed-identity access token>
Content-Type: application/json
```

The managed-identity token is generated by APIM policy; it is not configured in
the request body or in a named value.

#### Backend and outbound stages

The backend and outbound stages contain only `<base />`. The backend sends the
transformed request to the Service Bus REST endpoint. The outbound stage passes
the Service Bus response without adding custom headers or changing the response
body.

Because no parent policy is currently added by the Bicep module, the inherited
`<base />` statements do not add extra transformations in this demo. APIM
diagnostics and subscription-key validation still operate according to the
service, API, product, and operation configuration.

#### Error policy

If authentication, body parsing, routing, or the backend call fails, `<on-error>`
runs. It adds `context.LastError` details to a JSON object containing:

- `EventTime`
- `ErrorMessage`
- `ErrorReason`
- `ErrorSource`
- `ErrorScope`
- `ErrorSection`

It returns HTTP 500 with the reason `Error` and a `Content-Type` of
`application/json`. The policy does not preserve the original backend status
code or response body. It also exposes APIM error metadata to the caller, so
the returned fields should be reviewed before using this policy in production.

#### Security and routing considerations

- External callers authenticate to APIM with `Ocp-Apim-Subscription-Key`. The
  caller's Service Bus credentials are not used.
- APIM authenticates to Service Bus with managed identity and the namespace's
  Service Bus Data Sender role.
- The `queue_or_topic` route parameter is not allowlisted or validated against
  resources created by Bicep. The target queue or topic must already exist, and
  APIM must have sender access.
- The policy overrides any caller-supplied `Authorization` header; that header
  cannot be used to pass an alternate Service Bus credential.
- The route supports queue and topic send operations through the REST messages
  endpoint, but this operation does not expose receive or administration APIs.

The Application Insights diagnostic for APIM uses the W3C correlation protocol,
100 percent sampling, and the shared `func-{name}` Application Insights logger.
The generated and incoming trace values therefore give downstream telemetry a
trace ID that can be matched in Application Insights. The generated trace uses
the APIM request ID, so the APIM request and brokered processing can be linked
without requiring the client to supply a trace header.

The Function and Logic App consumers add the following context:

- The Function trigger receives `ServiceBusReceivedMessage`, reads
  `Diagnostic-Id`, `callerTrackingId`, and `customProperty1`, and writes them
  as custom dimensions on its request, trace, and synthetic Service Bus receive
  dependency.
- The Logic App enhanced telemetry tracks the same properties on its trigger
  and Cosmos DB action.
- A Service Bus node may not appear as a separate Azure resource in Application
  Map. It is represented by APIM's send dependency and the consumer receive
  telemetry that shares the W3C trace context.

The following query shows all telemetry for one explicit W3C trace:

```kusto
union requests, dependencies, traces, exceptions
| where timestamp > ago(1h)
| where operation_Id == "11111111111111111111111111111111"
| project timestamp, itemType, cloud_RoleName, operation_Id,
          operation_ParentId, name, message, success, resultCode,
          customDimensions
| order by timestamp asc
```

For an existing deployment, re-provision the infrastructure and deploy both
applications to apply these settings. The previous `logic-{name}` Application
Insights resource and its historical data are not deleted or migrated. Review
its retention, alerts, and other dependencies before removing it separately.

## Benefits of this Architecture

1. Integrate backend systems using a message broker to decouple services for scalability and reliability.
2. Allows work to be queued when backend systems are unavailable.
3. API Management provides publishing capability for HTTP APIs, promoting reuse and discoverability. It manages cross-cutting concerns such as authentication, throughput limits, and response caching.
4. Provide load leveling to handle bursts in workloads.
5. Multiple consumers (Function App + Logic App) demonstrate competing consumer patterns for parallel processing.
6. The Logic App provides a low-code workflow option alongside the code-first Function App.

### Potential Extensions

1. The Function can be converted to a durable function that orchestrates normalization and correlation of data prior to persisting to Cosmos DB.
2. Replace the queue with a **Service Bus topic and subscriptions** so both consumers process every message (fan-out pattern).
3. An Azure Event Grid could be integrated with Service Bus for cost optimization when messages arrive infrequently.
4. APIM can be configured to expose additional synchronous REST APIs.
5. The Logic App workflow can be extended with additional steps such as data transformation, error handling, or calling external APIs.
6. The Service Bus could be replaced by other messaging technology such as Event Hubs or Event Grid.

## Deploy solution to Azure

### Prerequisites

1. [Azure Developer CLI (azd)](https://aka.ms/azure-dev/install)
1. [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)
1. [.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0)
1. Azure Subscription. [Create one for free](https://azure.microsoft.com/free/).
1. Clone or fork of this repository.

### Deploy with Azure Developer CLI (Recommended)

Login to Azure:

```bash
azd auth login
```

Initialize and deploy from the repository directory:

```bash
cd app-templates-integration-services
azd up
```

During `azd up` you will be prompted for:

| Prompt | Description |
|--------|-------------|
| Environment name | A short name used to prefix all Azure resources (3-16 characters, e.g. `myintegration`) |
| Azure subscription | The subscription to deploy into |
| Azure location | The region for all resources (defaults to `westus2` if not specified). Override at any time with `azd env set AZURE_LOCATION "<region>"` |
| Publisher email | The email address for the API Management publisher |
| Publisher name | The display name for the API Management publisher |

The deployment provisions all infrastructure and deploys both the Function App and Logic App in a single step.

> **NOTE**: The deployment is ordered so that Service Bus, Cosmos DB, Function App, and Logic App deploy first. APIM only begins provisioning after those succeed. The APIM resource can take over an hour to provision.

To override the default location before deploying:

```bash
azd env set AZURE_LOCATION "westeurope"
azd up
```

To re-deploy after code changes without re-provisioning infrastructure:

```bash
azd deploy
```

To re-deploy only the Function App or Logic App individually:

```bash
azd deploy function
azd deploy logicapp
```

### Deploy with Azure CLI (Alternative)

Login to your Azure in your terminal.

```bash
az login
```

To check your subscription.

```bash
az account show
```

Run the deployment. The deployment will create the resource group "rg-\<Name suffix for resources\>". Make sure you are in the 'app-templates-integration-services' directory.

```bash
cd app-templates-integration-services

az deployment sub create --name "<unique deployment name>" --location "<Your Chosen Location>" --template-file infra/main.bicep --parameters name="<Name suffix for resources>" publisherEmail="<Publisher Email for APIM>" publisherName="<Publisher Name for APIM>"
```

> **NOTE**: When using `az deployment`, the Bicep templates provision all infrastructure including RBAC role assignments. However, you will need to deploy the Function App and Logic App code separately (e.g., via VS Code, GitHub Actions, or `az functionapp deployment`).

The following deployments will run:

![deployment times](media/s9.png)

>**NOTE**: The deployment is ordered so that APIM deploys last, after Service Bus, Cosmos DB, Function App, and Logic App succeed. The APIM deployment can take over an hour to complete.

## Validate Deployment

1. Use Curl or another tool to send a request as shown below to the "demo-queue" created during deployment. Make sure to send in the API key in the header "Ocp-Apim-Subscription-Key".

    ```bash
    curl -X POST https://<Your APIM Gateway URL>/sb-operations/demo-queue \
      -H 'Ocp-Apim-Subscription-Key:<Your APIM Subscription Key>' \
      -H 'Content-Type: application/json' \
      -H 'traceparent: 00-11111111111111111111111111111111-2222222222222222-01' \
      -d '{ "date" : "2026-04-11", "id" : "1", "data" : "Sending data via APIM->Service Bus->Function/LogicApp->CosmosDB" }'
    ```

    If using PowerShell use Invoke-WebRequest:

    ```powershell
    Invoke-WebRequest -Uri "https://<Your APIM Gateway URL>/sb-operations/demo-queue" `
      -Headers @{
        'Ocp-Apim-Subscription-Key' = '<Your APIM Subscription Key>'
        'Content-Type' = 'application/json'
        'traceparent' = '00-11111111111111111111111111111111-2222222222222222-01'
      } `
      -Method 'POST' `
      -Body '{ "date" : "2026-04-11", "id" : "1", "data" : "Sending data via APIM->Service Bus->Function/LogicApp->CosmosDB" }'
    ```

2. Go to your deployment of **Cosmos DB** in Azure Portal, click on **Data Explorer**, select `demo-database` -> `demo-container` -> **Items**. Select the first item and view the content. It will match the data submitted to the APIM gateway in step 1.

    ![Data in Cosmos DB](media/s10.png)

3. To verify which service processed the message:
    - **Function App**: Check the Function App's **Application Insights** -> **Live Metrics** or **Transaction Search** for the `SBtoCosmosDB` function invocation.
    - **Logic App**: In the Azure Portal, navigate to the Logic App -> **Workflows** -> **SimpleFlow** -> **Run History** to see completed workflow runs.

> **Tip**: Since the Function App and Logic App are competing consumers, send multiple messages to observe both services processing messages.

## Disclaimer

The code and deployment Bicep templates are for demonstration purposes only.
