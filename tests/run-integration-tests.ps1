[CmdletBinding()]
param(
    [string]$SubscriptionId = '21f4e318-7af6-40fa-a4a7-ab4a9635826a',
    [string]$ResourceGroup = 'rg-bb-wsib-demo',
    [string]$ApimName = 'apim-bb-wsib-demo-v2',
    [string]$FunctionAppName = 'func-bb-wsib-demo',
    [string]$LogicAppName = 'logic-bb-wsib-demo',
    [string]$ServiceBusNamespaceName = 'sb-bb-wsib-demo',
    [string]$QueueName = 'demo-queue',
    [string]$AppInsightsName = 'func-bb-wsib-demo',
    [string]$SubscriptionKey,
    [int]$ValidRequestCount = 30,
    [int]$InvalidTraceparentCount = 5,
    [int]$MissingSubscriptionKeyCount = 5,
    [int]$InvalidJsonCount = 5
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http -ErrorAction Stop

$runStartedUtc = [DateTime]::UtcNow
$runStartedIso = $runStartedUtc.ToString('o')
$timestamp = $runStartedUtc.ToString('yyyyMMdd-HHmmss')
$results = [System.Collections.Generic.List[object]]::new()
$explicitTraceIds = [System.Collections.Generic.List[string]]::new()

function Add-TestResult {
    param(
        [string]$Name,
        [bool]$Passed,
        [string]$Details,
        [int]$ActualStatus = 0,
        [int]$ExpectedStatus = 0
    )

    $state = if ($Passed) { 'PASS' } else { 'FAIL' }
    Write-Host "[$state] $Name - $Details"
    $results.Add([pscustomobject]@{
        name           = $Name
        passed         = $Passed
        details        = $Details
        actualStatus   = $ActualStatus
        expectedStatus = $ExpectedStatus
    })
}

function Invoke-ApimPost {
    param(
        [string]$Uri,
        [string]$Payload,
        [string]$SubscriptionKeyHeader,
        [string]$TraceparentHeader
    )

    $httpClient = [System.Net.Http.HttpClient]::new()
    $httpClient.Timeout = [TimeSpan]::FromSeconds(30)
    $request = [System.Net.Http.HttpRequestMessage]::new(
        [System.Net.Http.HttpMethod]::Post,
        $Uri
    )
    $request.Content = [System.Net.Http.StringContent]::new(
        $Payload,
        [System.Text.Encoding]::UTF8,
        'application/json'
    )

    if (-not [string]::IsNullOrWhiteSpace($SubscriptionKeyHeader)) {
        $request.Headers.TryAddWithoutValidation(
            'Ocp-Apim-Subscription-Key',
            $SubscriptionKeyHeader
        ) | Out-Null
    }

    if (-not [string]::IsNullOrWhiteSpace($TraceparentHeader)) {
        $request.Headers.TryAddWithoutValidation(
            'traceparent',
            $TraceparentHeader
        ) | Out-Null
    }

    try {
        $response = $httpClient.SendAsync($request).GetAwaiter().GetResult()
        $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        [pscustomobject]@{
            statusCode = [int]$response.StatusCode
            body       = $body
        }
    }
    finally {
        $request.Dispose()
        $httpClient.Dispose()
    }
}

function Invoke-AppInsightsQuery {
    param([string]$Query)

    $jsonOutput = & az monitor app-insights query `
        --app $AppInsightsName `
        --resource-group $ResourceGroup `
        --subscription $SubscriptionId `
        --analytics-query $Query `
        --offset 2h `
        --only-show-errors `
        --output json

    if ($LASTEXITCODE -ne 0) {
        throw "Application Insights query failed with exit code $LASTEXITCODE"
    }

    $jsonText = @($jsonOutput) -join "`n"
    $parsed = $jsonText | ConvertFrom-Json
    $table = $parsed.tables | Select-Object -First 1
    if ($null -eq $table) {
        return @()
    }

    $columnNames = @($table.columns | ForEach-Object { $_.name })
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($row in $table.rows) {
        $properties = [ordered]@{}
        for ($index = 0; $index -lt $columnNames.Count; $index++) {
            $properties[$columnNames[$index]] = $row[$index]
        }
        $rows.Add([pscustomobject]$properties)
    }

    return $rows
}

function Get-ApimSubscriptionKey {
    $baseUrl = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.ApiManagement/service/$ApimName"

    $masterSecretsUrl = "$baseUrl/subscriptions/master/listSecrets?api-version=2021-08-01"
    $masterSecretResponse = & az rest --method post --url $masterSecretsUrl --only-show-errors --output json
    if ($LASTEXITCODE -eq 0) {
        $masterSecretResponseObject = $masterSecretResponse | ConvertFrom-Json
        $masterKey = [string]$masterSecretResponseObject.primaryKey
        if (-not [string]::IsNullOrWhiteSpace($masterKey)) {
            return $masterKey
        }
    }

    $subscriptionsUrl = "$baseUrl/subscriptions?api-version=2021-08-01"
    $subscriptionResponse = & az rest --method get --url $subscriptionsUrl --only-show-errors --output json
    if ($LASTEXITCODE -ne 0) {
        throw "Could not list APIM subscriptions"
    }

    $subscriptionResponseObject = $subscriptionResponse | ConvertFrom-Json
    $activeSubscriptions = @(
        $subscriptionResponseObject.value |
            Where-Object { $_.properties.state -eq 'active' }
    )
    $orderedSubscriptions = [System.Collections.Generic.List[object]]::new()

    foreach ($subscription in $activeSubscriptions) {
        $serviceScope = $baseUrl.TrimEnd('/') + '/'
        if ($subscription.properties.scope -eq $serviceScope) {
            $orderedSubscriptions.Add($subscription)
        }
    }

    foreach ($scopeFragment in @('products/unlimited', 'products/starter')) {
        foreach ($subscription in $activeSubscriptions) {
            if (
                $subscription.properties.scope -like "*$scopeFragment" -and
                -not $orderedSubscriptions.Contains($subscription)
            ) {
                $orderedSubscriptions.Add($subscription)
            }
        }
    }

    foreach ($subscription in $activeSubscriptions) {
        if (-not $orderedSubscriptions.Contains($subscription)) {
            $orderedSubscriptions.Add($subscription)
        }
    }

    foreach ($subscription in $orderedSubscriptions) {
        $subscriptionId = $subscription.name
        $secretsUrl = "$baseUrl/subscriptions/$subscriptionId/listSecrets?api-version=2021-08-01"
        $secretResponse = & az rest --method post --url $secretsUrl --only-show-errors --output json
        if ($LASTEXITCODE -eq 0) {
            $secretResponseObject = $secretResponse | ConvertFrom-Json
            $candidateKey = [string]$secretResponseObject.primaryKey
            if (-not [string]::IsNullOrWhiteSpace($candidateKey)) {
                $serviceScope = $baseUrl.TrimEnd('/') + '/'
                if ($subscription.properties.scope -eq $serviceScope) {
                    return $candidateKey
                }

                $probePayload = @{
                    date = [DateTime]::UtcNow.ToString('yyyy-MM-dd')
                    id = "apim-key-probe-$timestamp"
                    data = 'Subscription key probe'
                } | ConvertTo-Json -Compress
                $probeResponse = Invoke-ApimPost `
                    -Uri $sendUri `
                    -Payload $probePayload `
                    -SubscriptionKeyHeader $candidateKey `
                    -TraceparentHeader ''
                if ($probeResponse.statusCode -eq 201) {
                    return $candidateKey
                }
            }
        }
    }

    throw 'No active APIM subscription key could be retrieved'
}

function Get-HttpStatus {
    param([string]$Uri)

    $status = & curl.exe --silent --show-error --output NUL --write-out '%{http_code}' --location $Uri
    if ($LASTEXITCODE -ne 0) {
        return 0
    }
    return [int]$status
}

function New-TraceId {
    return ([Guid]::NewGuid().ToString('N'))
}

function New-SpanId {
    $guidBytes = [Guid]::NewGuid().ToByteArray()
    $hex = ([System.BitConverter]::ToString($guidBytes)).Replace('-', '').ToLowerInvariant()
    return $hex.Substring(0, 16)
}

Write-Host "Integration test run started: $runStartedIso"
Write-Host "Target resource group: $ResourceGroup"
Write-Host "Target subscription: $SubscriptionId"

& az account set --subscription $SubscriptionId
if ($LASTEXITCODE -ne 0) {
    throw "Could not select subscription $SubscriptionId"
}

$apim = (& az apim show `
    --resource-group $ResourceGroup `
    --name $ApimName `
    --subscription $SubscriptionId `
    --only-show-errors `
    --output json) | ConvertFrom-Json

$operationBaseUri = ($apim.gatewayUrl.TrimEnd('/') + '/sb-operations/')
$sendUri = $operationBaseUri + $QueueName

if ([string]::IsNullOrWhiteSpace($SubscriptionKey)) {
    $SubscriptionKey = Get-ApimSubscriptionKey
}

$functionUri = "https://$FunctionAppName.azurewebsites.net/"
$logicUri = "https://$LogicAppName.azurewebsites.net/"

$functionStatus = Get-HttpStatus -Uri $functionUri
$AddFunctionResult = $functionStatus -eq 200
Add-TestResult `
    -Name 'IT-01 Function App endpoint health' `
    -Passed $AddFunctionResult `
    -Details "GET $functionUri returned HTTP $functionStatus" `
    -ActualStatus $functionStatus `
    -ExpectedStatus 200

$logicStatus = Get-HttpStatus -Uri $logicUri
$logicPassed = $logicStatus -eq 200
Add-TestResult `
    -Name 'IT-02 Logic App endpoint health' `
    -Passed $logicPassed `
    -Details "GET $logicUri returned HTTP $logicStatus" `
    -ActualStatus $logicStatus `
    -ExpectedStatus 200

$validSuccessCount = 0
for ($index = 1; $index -le $ValidRequestCount; $index++) {
    $traceId = New-TraceId
    $spanId = New-SpanId
    $traceparent = "00-$traceId-$spanId-01"
    $id = "demo-{0:yyyyMMdd-HHmmss}-{1:D3}-{2}" -f [DateTime]::UtcNow, $index, (New-TraceId).Substring(0, 8)
    $payload = @{
        date = [DateTime]::UtcNow.ToString('yyyy-MM-dd')
        id = $id
        data = "Integration demo valid request $index"
    } | ConvertTo-Json -Compress

    $response = Invoke-ApimPost `
        -Uri $sendUri `
        -Payload $payload `
        -SubscriptionKeyHeader $SubscriptionKey `
        -TraceparentHeader $traceparent

    if ($response.statusCode -eq 201) {
        $validSuccessCount++
        $explicitTraceIds.Add($traceId)
    }

    Start-Sleep -Milliseconds 100
}

$validPassed = $validSuccessCount -eq $ValidRequestCount
Add-TestResult `
    -Name 'IT-03 Valid JSON with explicit W3C traceparent' `
    -Passed $validPassed `
    -Details "Accepted $validSuccessCount of $ValidRequestCount requests with HTTP 201" `
    -ActualStatus $validSuccessCount `
    -ExpectedStatus $ValidRequestCount

$invalidTraceSuccessCount = 0
for ($index = 1; $index -le $InvalidTraceparentCount; $index++) {
    $id = "fallback-trace-{0:yyyyMMdd-HHmmss}-{1:D2}-{2}" -f [DateTime]::UtcNow, $index, (New-TraceId).Substring(0, 8)
    $payload = @{
        date = [DateTime]::UtcNow.ToString('yyyy-MM-dd')
        id = $id
        data = "Integration demo invalid traceparent fallback $index"
    } | ConvertTo-Json -Compress

    $response = Invoke-ApimPost `
        -Uri $sendUri `
        -Payload $payload `
        -SubscriptionKeyHeader $SubscriptionKey `
        -TraceparentHeader 'invalid-traceparent'

    if ($response.statusCode -eq 201) {
        $invalidTraceSuccessCount++
    }

    Start-Sleep -Milliseconds 100
}

$invalidTracePassed = $invalidTraceSuccessCount -eq $InvalidTraceparentCount
Add-TestResult `
    -Name 'IT-04 Invalid traceparent APIM fallback' `
    -Passed $invalidTracePassed `
    -Details "Accepted $invalidTraceSuccessCount of $InvalidTraceparentCount fallback requests with HTTP 201" `
    -ActualStatus $invalidTraceSuccessCount `
    -ExpectedStatus $InvalidTraceparentCount

$missingKeySuccessCount = 0
for ($index = 1; $index -le $MissingSubscriptionKeyCount; $index++) {
    $payload = @{
        date = [DateTime]::UtcNow.ToString('yyyy-MM-dd')
        id = "missing-key-$timestamp-$index"
        data = "This request should be denied"
    } | ConvertTo-Json -Compress

    $response = Invoke-ApimPost `
        -Uri $sendUri `
        -Payload $payload `
        -SubscriptionKeyHeader '' `
        -TraceparentHeader ''

    if (
        $response.statusCode -in @(401, 403) -or
        ($response.statusCode -eq 500 -and $response.body -match 'SubscriptionKeyNotFound')
    ) {
        $missingKeySuccessCount++
    }

    Start-Sleep -Milliseconds 100
}

$missingKeyPassed = $missingKeySuccessCount -eq $MissingSubscriptionKeyCount
Add-TestResult `
    -Name 'IT-05 Missing APIM subscription key denied' `
    -Passed $missingKeyPassed `
    -Details "Rejected $missingKeySuccessCount of $MissingSubscriptionKeyCount requests with HTTP 401/403 or APIM 500 SubscriptionKeyNotFound" `
    -ActualStatus $missingKeySuccessCount `
    -ExpectedStatus $MissingSubscriptionKeyCount

$invalidJsonSuccessCount = 0
for ($index = 1; $index -le $InvalidJsonCount; $index++) {
    $payload = '[{"date":"2026-11-26","id":"invalid-array-' + $timestamp + '-' + $index + '","data":"JObject is required"}]'
    $response = Invoke-ApimPost `
        -Uri $sendUri `
        -Payload $payload `
        -SubscriptionKeyHeader $SubscriptionKey `
        -TraceparentHeader ''

    if (
        $response.statusCode -eq 500 -and
        $response.body -match 'ErrorReason' -and
        $response.body -notmatch 'SubscriptionKey(NotFound|Invalid)'
    ) {
        $invalidJsonSuccessCount++
    }

    Start-Sleep -Milliseconds 100
}

$invalidJsonPassed = $invalidJsonSuccessCount -eq $InvalidJsonCount
Add-TestResult `
    -Name 'IT-06 JSON object validation failure' `
    -Passed $invalidJsonPassed `
    -Details "Observed $invalidJsonSuccessCount of $InvalidJsonCount policy failures with HTTP 500" `
    -ActualStatus $invalidJsonSuccessCount `
    -ExpectedStatus $InvalidJsonCount

Write-Host ''
Write-Host 'Waiting 45 seconds for Service Bus consumers and Application Insights ingestion...'
Start-Sleep -Seconds 45

$apimRequestRows = @()
$functionRequestRows = @()
$traceRows = @()
$dependencyRows = @()
$correlationRows = @()
$cosmosDependencyRows = @()

$apimQuery = "requests | where timestamp >= todatetime('$runStartedIso') | where cloud_RoleName contains 'apim-bb-wsib-demo-v2' | summarize Count=count(), Failed=countif(success == false) by cloud_RoleName"
$apimRequestRows = @(Invoke-AppInsightsQuery -Query $apimQuery)

$functionQuery = "requests | where timestamp >= todatetime('$runStartedIso') | where name =~ 'SBtoCosmosDB' or cloud_RoleName contains 'SB_Integration' or cloud_RoleName contains 'func-bb-wsib-demo' | summarize Count=count(), Successful=countif(success == true), Failed=countif(success == false) by cloud_RoleName, name"
$functionRequestRows = @(Invoke-AppInsightsQuery -Query $functionQuery)

$traceQuery = "traces | where timestamp >= todatetime('$runStartedIso') | summarize Count=count() by cloud_RoleName"
$traceRows = @(Invoke-AppInsightsQuery -Query $traceQuery)

$dependencyQuery = "dependencies | where timestamp >= todatetime('$runStartedIso') | summarize Count=count(), Failed=countif(success == false) by cloud_RoleName, type"
$dependencyRows = @(Invoke-AppInsightsQuery -Query $dependencyQuery)

$cosmosDependencyQuery = "dependencies | where timestamp >= todatetime('$runStartedIso') | where type =~ 'Azure DocumentDB' and name =~ 'Create document' | summarize Count=count(), Failed=countif(success == false) by type, target, name"
$cosmosDependencyRows = @(Invoke-AppInsightsQuery -Query $cosmosDependencyQuery)

if ($explicitTraceIds.Count -gt 0) {
    $firstTraceId = $explicitTraceIds[0]
    $correlationQuery = "union requests,dependencies,traces,exceptions | where timestamp >= todatetime('$runStartedIso') | where operation_Id == '$firstTraceId' | summarize Count=count() by itemType, cloud_RoleName"
    $correlationRows = @(Invoke-AppInsightsQuery -Query $correlationQuery)
} else {
    $firstTraceId = ''
}

$apimTelemetryCount = 0
foreach ($row in $apimRequestRows) {
    $apimTelemetryCount += [int]$row.Count
}

$functionTelemetryCount = 0
foreach ($row in $functionRequestRows) {
    $functionTelemetryCount += [int]$row.Count
}

$traceTelemetryCount = 0
foreach ($row in $traceRows) {
    $traceTelemetryCount += [int]$row.Count
}

$dependencyTelemetryCount = 0
foreach ($row in $dependencyRows) {
    $dependencyTelemetryCount += [int]$row.Count
}

$cosmosDependencyCount = 0
$cosmosDependencyFailures = 0
foreach ($row in $cosmosDependencyRows) {
    $cosmosDependencyCount += [int]$row.Count
    if ($row.PSObject.Properties.Name -contains 'Failed') {
        $cosmosDependencyFailures += [int]$row.Failed
    }
}

$telemetryPassed = $apimTelemetryCount -gt 0
Add-TestResult `
    -Name 'IT-07 Application Insights APIM telemetry' `
    -Passed $telemetryPassed `
    -Details "Observed $apimTelemetryCount APIM request telemetry record(s) since test start" `
    -ActualStatus $apimTelemetryCount `
    -ExpectedStatus 1

if ($explicitTraceIds.Count -gt 0) {
    $correlationPassed = $correlationRows.Count -gt 0
    Add-TestResult `
        -Name 'IT-08 Explicit W3C trace correlation' `
        -Passed $correlationPassed `
        -Details "Trace $firstTraceId returned $($correlationRows.Count) telemetry role/type row(s)" `
        -ActualStatus $correlationRows.Count `
        -ExpectedStatus 1
}

$queueJson = & az servicebus queue show `
    --resource-group $ResourceGroup `
    --namespace-name $ServiceBusNamespaceName `
    --name $QueueName `
    --subscription $SubscriptionId `
    --only-show-errors `
    --output json

if ($LASTEXITCODE -ne 0) {
    throw 'Could not read the demo-queue runtime state'
}

$queueDetails = $queueJson | ConvertFrom-Json
$activeQueueCount = [int]$queueDetails.countDetails.activeMessageCount
$deadLetterQueueCount = [int]$queueDetails.countDetails.deadLetterMessageCount
$scheduledQueueCount = [int]$queueDetails.countDetails.scheduledMessageCount
$queuePassed = $activeQueueCount -eq 0 -and $deadLetterQueueCount -eq 0 -and $scheduledQueueCount -eq 0
Add-TestResult `
    -Name 'IT-09 Service Bus queue drained' `
    -Passed $queuePassed `
    -Details "Active=$activeQueueCount, DeadLetter=$deadLetterQueueCount, Scheduled=$scheduledQueueCount" `
    -ActualStatus $activeQueueCount `
    -ExpectedStatus 0

$cosmosPassed = $cosmosDependencyCount -gt 0 -and $cosmosDependencyFailures -eq 0
Add-TestResult `
    -Name 'IT-10 Cosmos DB create-document telemetry' `
    -Passed $cosmosPassed `
    -Details "Observed $cosmosDependencyCount successful Cosmos DocumentDB create operations with $cosmosDependencyFailures failures" `
    -ActualStatus $cosmosDependencyCount `
    -ExpectedStatus 1

$passedCount = @($results | Where-Object { $_.passed }).Count
$failedCount = @($results | Where-Object { -not $_.passed }).Count

Write-Host ''
Write-Host "Traffic summary: $validSuccessCount valid, $invalidTraceSuccessCount invalid-trace fallback, $missingKeySuccessCount unauthorized, $invalidJsonSuccessCount invalid JSON"
Write-Host "Application Insights: APIM=$apimTelemetryCount, Function=$functionTelemetryCount, Traces=$traceTelemetryCount, Dependencies=$dependencyTelemetryCount"
Write-Host "Service Bus: Active=$activeQueueCount, DeadLetter=$deadLetterQueueCount, Scheduled=$scheduledQueueCount"
Write-Host "Cosmos DB create-document telemetry: $cosmosDependencyCount successful, $cosmosDependencyFailures failed"
if ($explicitTraceIds.Count -gt 0) {
    Write-Host "Correlation trace ID: $firstTraceId"
}
Write-Host ''
Write-Host "Test result: $passedCount passed, $failedCount failed"

$reportDirectory = Join-Path $PSScriptRoot 'results'
New-Item -ItemType Directory -Path $reportDirectory -Force | Out-Null
$reportPath = Join-Path $reportDirectory "integration-test-results-$timestamp.json"

$report = [ordered]@{
    runStartedUtc             = $runStartedIso
    runFinishedUtc            = [DateTime]::UtcNow.ToString('o')
    subscriptionId            = $SubscriptionId
    resourceGroup             = $ResourceGroup
    apimGatewayUrl            = $apim.gatewayUrl
    sendUri                   = $sendUri
    applicationInsightsName   = $AppInsightsName
    totals                    = [ordered]@{
        passed = $passedCount
        failed = $failedCount
        validRequests = $validSuccessCount
        invalidTraceparentRequests = $invalidTraceSuccessCount
        missingSubscriptionKeyRequests = $missingKeySuccessCount
        invalidJsonRequests = $invalidJsonSuccessCount
    }
    applicationInsights       = [ordered]@{
        apimRequests = $apimTelemetryCount
        functionRequests = $functionTelemetryCount
        traces = $traceTelemetryCount
        dependencies = $dependencyTelemetryCount
        cosmosCreateDocumentOperations = $cosmosDependencyCount
        cosmosCreateDocumentFailures = $cosmosDependencyFailures
        correlationTraceId = $firstTraceId
    }
    serviceBus                = [ordered]@{
        namespace = $ServiceBusNamespaceName
        queue = $QueueName
        activeMessageCount = $activeQueueCount
        deadLetterMessageCount = $deadLetterQueueCount
        scheduledMessageCount = $scheduledQueueCount
    }
    testCases                 = @($results)
    applicationInsightsRows   = [ordered]@{
        apimRequests = @($apimRequestRows)
        functionRequests = @($functionRequestRows)
        traces = @($traceRows)
        dependencies = @($dependencyRows)
        cosmosCreates = @($cosmosDependencyRows)
        correlation = @($correlationRows)
    }
}

$report | ConvertTo-Json -Depth 12 | Set-Content -Path $reportPath -Encoding UTF8
Write-Host "JSON report: $reportPath"

if ($failedCount -gt 0) {
    exit 1
}
