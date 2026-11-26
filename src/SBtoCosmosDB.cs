using System.Diagnostics;
using System.Text.RegularExpressions;
using System.Text.Json;
using Azure.Messaging.ServiceBus;
using Microsoft.ApplicationInsights;
using Microsoft.ApplicationInsights.DataContracts;
using Microsoft.ApplicationInsights.Extensibility;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;

namespace SB_Integration_CosmosDB
{
    public class SBtoCosmosDB
    {
        private readonly ILogger<SBtoCosmosDB> _logger;
        private readonly TelemetryClient _telemetryClient;

        public SBtoCosmosDB(ILogger<SBtoCosmosDB> logger, TelemetryClient telemetryClient)
        {
            _logger = logger;
            _telemetryClient = telemetryClient;
        }

        [Function(nameof(SBtoCosmosDB))]
        [CosmosDBOutput("demo-database", "demo-container", Connection = "CosmosDbConnectionString", CreateIfNotExists = true)]
        public object? Run(
            [ServiceBusTrigger("demo-queue", Connection = "SBConnectionString")] ServiceBusReceivedMessage message)
        {
            string myQueueItem = message.Body.ToString();
            string diagnosticId = GetApplicationProperty(message, "Diagnostic-Id");
            string callerTrackingId = GetApplicationProperty(message, "callerTrackingId");
            string customProperty1 = GetApplicationProperty(message, "customProperty1");

            Activity? activity = null;
            IOperationHolder<RequestTelemetry>? operation = null;

            if (IsValidTraceparent(diagnosticId))
            {
                activity = new Activity("ServiceBusProcessor.ProcessMessage");
                activity.SetParentId(diagnosticId);
                activity.Start();
                operation = _telemetryClient.StartOperation<RequestTelemetry>(
                    "SBtoCosmosDB",
                    activity.RootId,
                    activity.ParentId);
            }
            else
            {
                operation = _telemetryClient.StartOperation<RequestTelemetry>("SBtoCosmosDB");
            }

            operation.Telemetry.Context.Operation.Name = "SBtoCosmosDB";
            operation.Telemetry.Properties["Diagnostic-Id"] = diagnosticId;
            operation.Telemetry.Properties["callerTrackingId"] = callerTrackingId;
            operation.Telemetry.Properties["customProperty1"] = customProperty1;
            operation.Telemetry.Properties["ServiceBus.MessageId"] = message.MessageId;

            if (IsValidJson(myQueueItem))
            {
                TrackServiceBusReceive(message, diagnosticId, callerTrackingId);
                _telemetryClient.TrackTrace(
                    "C# ServiceBus queue trigger function processed message",
                    Microsoft.ApplicationInsights.DataContracts.SeverityLevel.Information,
                    new Dictionary<string, string>
                    {
                        ["Diagnostic-Id"] = diagnosticId,
                        ["callerTrackingId"] = callerTrackingId,
                        ["customProperty1"] = customProperty1,
                        ["ServiceBus.MessageId"] = message.MessageId
                    });
                operation.Telemetry.Success = true;
                _logger.LogInformation(
                    "C# ServiceBus queue trigger function processed message. MessageId={MessageId} DiagnosticId={DiagnosticId} CallerTrackingId={CallerTrackingId}",
                    message.MessageId,
                    diagnosticId,
                    callerTrackingId);
                operation.Dispose();
                activity?.Dispose();
                return myQueueItem;
            }

            _logger.LogError("The message failed JSON validation. Please provide valid JSON: {Message}", myQueueItem);
            operation.Telemetry.Success = false;
            operation.Dispose();
            activity?.Dispose();
            throw new InvalidOperationException($"Failed to process message: {myQueueItem}");
        }

        private void TrackServiceBusReceive(
            ServiceBusReceivedMessage message,
            string diagnosticId,
            string callerTrackingId)
        {
            string namespaceName = Environment.GetEnvironmentVariable("SBConnectionString__fullyQualifiedNamespace")
                ?? "sb-bb-wsib-demo.servicebus.windows.net";
            var dependency = new DependencyTelemetry
            {
                Name = "Receive demo-queue",
                Type = "Azure Service Bus",
                Target = namespaceName,
                Data = $"demo-queue/{message.MessageId}",
                Success = true,
                Timestamp = DateTimeOffset.UtcNow,
                Duration = TimeSpan.Zero,
                ResultCode = "200"
            };
            dependency.Properties["Diagnostic-Id"] = diagnosticId;
            dependency.Properties["callerTrackingId"] = callerTrackingId;
            dependency.Properties["ServiceBus.MessageId"] = message.MessageId;
            _telemetryClient.TrackDependency(dependency);
        }

        private static string GetApplicationProperty(ServiceBusReceivedMessage message, string propertyName)
        {
            if (message.ApplicationProperties.TryGetValue(propertyName, out object? value))
            {
                return value?.ToString()?.Trim().Trim('"') ?? string.Empty;
            }

            return string.Empty;
        }

        private static bool IsValidTraceparent(string traceparent)
        {
            return Regex.IsMatch(
                traceparent,
                @"^00-(?!0{32})[0-9a-f]{32}-(?!0{16})[0-9a-f]{16}-[0-9a-f]{2}$",
                RegexOptions.IgnoreCase);
        }

        private bool IsValidJson(string potentialJson)
        {
            try
            {
                JsonDocument.Parse(potentialJson);
                return true;
            }
            catch (JsonException)
            {
                return false;
            }
        }
    }
}
