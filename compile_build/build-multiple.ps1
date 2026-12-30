# ============================================================
# BULK MAINFRAME COMPILATION
# CMD --> .\compile_build\build-multiple.ps1
# ============================================================

param(
    [string]$EnvironmentName,

    [switch]$ShowNotification,

    [switch]$ThrowOnFailure
)

$ErrorActionPreference = "Stop"

function Format-ElapsedTime {

    param(
        [Parameter(Mandatory = $true)]
        [TimeSpan]$Elapsed
    )

    $Hours = [int][Math]::Floor($Elapsed.TotalHours)
    return "{0:00}:{1:00}:{2:00}" -f $Hours, $Elapsed.Minutes, $Elapsed.Seconds
}

# ------------------------------------------------------------
# CONFIGURATION
# ------------------------------------------------------------

$BuildFolder = $PSScriptRoot
$ProjectRoot = Split-Path $BuildFolder -Parent
$EnvironmentRegistryFile = Join-Path $ProjectRoot "mainframe-environments.json"

$ProgramFile = Join-Path $BuildFolder "bulk_compile_programs.txt"
$BuildScript = Join-Path $BuildFolder "build.ps1"
$LogFolder   = Join-Path $BuildFolder "logs"
$MaxLogFiles = 10

if (-not (Test-Path -LiteralPath $EnvironmentRegistryFile -PathType Leaf)) {
    throw "Environment registry file not found: $EnvironmentRegistryFile"
}

try {
    $MainframeConfiguration = Get-Content -LiteralPath $EnvironmentRegistryFile -Raw |
        ConvertFrom-Json
}
catch {
    throw "Unable to read environment registry: $($_.Exception.Message)"
}

if ([string]::IsNullOrWhiteSpace($EnvironmentName)) {
    $EnvironmentName = [string]$MainframeConfiguration.activeEnvironment
}

if ([string]::IsNullOrWhiteSpace($EnvironmentName) -or $EnvironmentName -cnotmatch '^[A-Za-z0-9_-]+$') {
    throw "Invalid or missing environment name. Set activeEnvironment in $EnvironmentRegistryFile or pass -EnvironmentName."
}

$EnvironmentProperty = $MainframeConfiguration.environments.PSObject.Properties[$EnvironmentName]

if (-not $EnvironmentProperty) {
    $AvailableEnvironments = @($MainframeConfiguration.environments.PSObject.Properties.Name) -join ", "
    throw "Environment '$EnvironmentName' is not configured in $EnvironmentRegistryFile. Available environments: $AvailableEnvironments"
}

$EnvironmentProfilePath = [string]$EnvironmentProperty.Value
if ([string]::IsNullOrWhiteSpace($EnvironmentProfilePath)) {
    throw "Environment '$EnvironmentName' has no profile file configured in $EnvironmentRegistryFile."
}

$EnvironmentConfigFile = Join-Path $ProjectRoot $EnvironmentProfilePath
if (-not (Test-Path -LiteralPath $EnvironmentConfigFile -PathType Leaf)) {
    throw "Environment profile file not found for '$EnvironmentName': $EnvironmentConfigFile"
}

try {
    $EnvironmentConfig = Get-Content -LiteralPath $EnvironmentConfigFile -Raw |
        ConvertFrom-Json
}
catch {
    throw "Unable to read environment profile '$EnvironmentName': $($_.Exception.Message)"
}

$SourceLibraries = $EnvironmentConfig.libraries.source

if (-not $SourceLibraries) {
    throw "Environment '$EnvironmentName' does not define source libraries in $EnvironmentConfigFile."
}

function Remove-OldBulkSummaries {

    param(
        [Parameter(Mandatory = $true)]
        [string]$Directory,

        [Parameter(Mandatory = $true)]
        [int]$MaxFiles
    )

    $SummaryFiles = @(
        Get-ChildItem -LiteralPath $Directory `
            -Filter "BulkBuild_*.txt" `
            -File |
        Where-Object {
            $_.Name -match '^BulkBuild_[0-9]{8}_[0-9]{6}\.txt$'
        } |
        Sort-Object Name -Descending
    )

    if ($SummaryFiles.Count -le $MaxFiles) {
        return
    }

    foreach ($File in ($SummaryFiles | Select-Object -Skip $MaxFiles)) {
        Remove-Item -LiteralPath $File.FullName -Force
        Write-Host "Deleted old bulk summary: $($File.Name)" -ForegroundColor Yellow
    }
}

# ------------------------------------------------------------
# VALIDATION
# ------------------------------------------------------------

if (-not (Test-Path $ProgramFile)) {
    throw "Program file not found: $ProgramFile"
}

if (-not (Test-Path $BuildScript)) {
    throw "Build script not found: $BuildScript"
}

if (-not (Test-Path $LogFolder)) {
    New-Item -ItemType Directory -Path $LogFolder -Force |
        Out-Null
}

# ------------------------------------------------------------
# READ CONFIGURATION
# ------------------------------------------------------------

$Programs = @()

$SourceType = ""
$Library = ""

foreach ($Line in Get-Content $ProgramFile) {

    $Line = $Line.Trim()

    if ($Line -eq "" -or $Line.StartsWith("#")) {
        continue
    }

    if ($Line -eq "[GIT]") {
        $SourceType = "GIT"
        $Library = ""
        continue
    }

    if ($Line -eq "[MAINFRAME]") {
        $SourceType = "MAINFRAME"
        $Library = ""
        continue
    }

    if ($Line -match "^LIBRARY=(.+)$") {
        $LibraryEntry = $Matches[1].Trim()
        $LibraryProperty = $SourceLibraries.PSObject.Properties[$LibraryEntry]

        if ($LibraryProperty) {
            $Library = [string]$LibraryProperty.Value
        }
        else {
            $DatasetPattern = '^[A-Za-z@#$][A-Za-z0-9@#$]{0,7}(?:\.[A-Za-z@#$][A-Za-z0-9@#$]{0,7})+$'

            if ($LibraryEntry -notmatch $DatasetPattern) {
                throw "Invalid source library '$LibraryEntry'. Use a configured source library key or a fully qualified dataset name."
            }

            $ConfiguredSourceLibraries = @(
                $SourceLibraries.PSObject.Properties |
                ForEach-Object { [string]$_.Value }
            )

            if ($ConfiguredSourceLibraries -notcontains $LibraryEntry) {
                throw "Source dataset '$LibraryEntry' is not configured for environment '$EnvironmentName'."
            }

            $Library = $LibraryEntry.ToUpperInvariant()
        }
        continue
    }

    if ($SourceType -eq "") {
        throw "Source section missing for program: $Line"
    }

    if ($SourceType -eq "MAINFRAME" -and $Library -eq "") {
        throw "Mainframe library missing for program: $Line"
    }

    $Programs += [PSCustomObject]@{
        ProgramName = $Line
        SourceType  = $SourceType
        Library     = $Library
    }
}

if ($Programs.Count -eq 0) {
    throw "No programs found in bulk_compile_programs.txt"
}

# ------------------------------------------------------------
# START BULK COMPILATION
# ------------------------------------------------------------

$Results = @()

$SuccessCount = 0
$WarningCount = 0
$FailedCount = 0
$ProgramIndex = 0
$BulkStartedAt = Get-Date
$BulkStopwatch = [System.Diagnostics.Stopwatch]::StartNew()

Write-Host ""
Write-Host "============================================"
Write-Host "        BULK MAINFRAME COMPILATION"
Write-Host "============================================"
Write-Host "Total Programs : $($Programs.Count)"
Write-Host "Environment    : $EnvironmentName"
Write-Host "Started        : $($BulkStartedAt.ToString('yyyy-MM-dd HH:mm:ss'))"

foreach ($Program in $Programs) {

    $ProgramIndex++
    $ProgramStartedAt = Get-Date
    $ProgramStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $ProgramName = $Program.ProgramName
    $SourceType  = $Program.SourceType
    $Library     = $Program.Library

    Write-Host ""
    Write-Host "--------------------------------------------"
    Write-Host "Program : $ProgramIndex of $($Programs.Count) - $ProgramName"
    Write-Host "Source  : $SourceType"
    Write-Host "Library : $Library"
    Write-Host "Started : $($ProgramStartedAt.ToString('yyyy-MM-dd HH:mm:ss'))"
    Write-Host "--------------------------------------------"

    $ReturnCode = "UNKNOWN"
    $Status = "FAILED"

    try {

        # ----------------------------------------------------
        # CALL EXISTING SINGLE BUILD SCRIPT
        # ----------------------------------------------------

        if ($SourceType -eq "MAINFRAME") {
            $SourceFile = "\zosmf\$Library\$ProgramName.cbl"
        }
        else {
            $SourceMatches = @(
                Get-ChildItem -LiteralPath $ProjectRoot `
                    -Filter "$ProgramName.cbl" `
                    -File `
                    -Recurse |
                Where-Object {
                    $_.FullName -notlike "$BuildFolder\*"
                }
            )

            if ($SourceMatches.Count -eq 0) {
                throw "Local COBOL source not found for $ProgramName under $ProjectRoot"
            }

            if ($SourceMatches.Count -gt 1) {
                throw "Multiple local COBOL sources found for ${ProgramName}: $($SourceMatches.FullName -join ', ')"
            }

            $SourceFile = $SourceMatches[0].FullName
        }

        $OutputLines = @()

        & (Join-Path $PSHOME "powershell.exe") `
            -NoProfile `
            -ExecutionPolicy Bypass `
            -File $BuildScript `
            -SourceFile $SourceFile `
            -EnvironmentName $EnvironmentName `
            -NoNotification `
            -NoJobLog 2>&1 |
        ForEach-Object {
            $OutputLines += [string]$_
            Write-Host $_
        }
        $BuildExitCode = $LASTEXITCODE

        $OutputText = $OutputLines -join "`n"

        # ----------------------------------------------------
        # EXTRACT RETURN CODE
        # ----------------------------------------------------

        if ($OutputText -match 'Return Code\s*:\s*CC\s*0*(\d+)') {
            $ReturnCode = "CC {0:D4}" -f [int]$Matches[1]
        }

        # ----------------------------------------------------
        # DETERMINE STATUS
        # ----------------------------------------------------

        if ($BuildExitCode -ne 0) {
            $Status = "FAILED"
            $FailedCount++
        }
        elseif ($ReturnCode -match '^CC\s+(\d+)$') {
            $NumericReturnCode = [int]$Matches[1]

            if ($NumericReturnCode -eq 0) {
                $Status = "SUCCESS"
                $SuccessCount++
            }
            elseif ($NumericReturnCode -le 4) {
                $Status = "WARNING"
                $WarningCount++
            }
            else {
                $Status = "FAILED"
                $FailedCount++
            }
        }
        else {
            $Status = "FAILED"
            $FailedCount++
        }

    }
    catch {

        Write-Host "Compilation failed: $_" -ForegroundColor Red

        $ReturnCode = "ERROR"
        $Status = "FAILED"
        $FailedCount++
    }

    $ProgramStopwatch.Stop()
    $ProgramCompletedAt = Get-Date
    $ProgramElapsedTime = Format-ElapsedTime -Elapsed $ProgramStopwatch.Elapsed

    # --------------------------------------------------------
    # STORE RESULT
    # --------------------------------------------------------

    $Results += [PSCustomObject]@{
        SrNo       = $ProgramIndex
        Program    = $ProgramName
        StartedAt  = $ProgramStartedAt.ToString("yyyy-MM-dd HH:mm:ss")
        CompletedAt = $ProgramCompletedAt.ToString("yyyy-MM-dd HH:mm:ss")
        Elapsed    = $ProgramElapsedTime
        Source     = $SourceType
        Library    = $Library
        ReturnCode = $ReturnCode
        Status     = $Status
    }

    Write-Host ""
    Write-Host "Build Status : $Status"
    Write-Host "Return Code  : $ReturnCode"
    Write-Host "Completed    : $($ProgramCompletedAt.ToString('yyyy-MM-dd HH:mm:ss'))"
    Write-Host "Elapsed      : $ProgramElapsedTime"
}

$BulkStopwatch.Stop()
$BulkCompletedAt = Get-Date
$BulkElapsedTime = Format-ElapsedTime -Elapsed $BulkStopwatch.Elapsed
$SortedResults = @(
    $Results |
    Sort-Object SrNo
)

# ------------------------------------------------------------
# FINAL SUMMARY
# ------------------------------------------------------------

Write-Host ""
Write-Host "============================================"
Write-Host "           BULK BUILD SUMMARY"
Write-Host "============================================"

$SortedResults |
    Format-Table SrNo, Program, StartedAt, ReturnCode, Status, CompletedAt, Elapsed, Source, Library -AutoSize

Write-Host "Total Programs : $($Programs.Count)"
Write-Host "Processed      : $($Results.Count)/$($Programs.Count)"
Write-Host "Started        : $($BulkStartedAt.ToString('yyyy-MM-dd HH:mm:ss'))"
Write-Host "Completed      : $($BulkCompletedAt.ToString('yyyy-MM-dd HH:mm:ss'))"
Write-Host "Elapsed        : $BulkElapsedTime"
Write-Host "Success        : $SuccessCount"
Write-Host "Warnings       : $WarningCount"
Write-Host "Failed         : $FailedCount"

# ------------------------------------------------------------
# SAVE SUMMARY LOG
# ------------------------------------------------------------

$Timestamp = Get-Date -Format "yyyyMMdd_HHmmss"

$SummaryFile = Join-Path $LogFolder "BulkBuild_$Timestamp.txt"

$SummaryText = @(
    "BULK MAINFRAME BUILD SUMMARY"
    "============================================"
    "Date: $(Get-Date)"
    ""
    "Started        : $($BulkStartedAt.ToString('yyyy-MM-dd HH:mm:ss'))"
    "Completed      : $($BulkCompletedAt.ToString('yyyy-MM-dd HH:mm:ss'))"
    "Elapsed        : $BulkElapsedTime"
    ""
    ($SortedResults | Format-Table SrNo, Program, StartedAt, ReturnCode, Status, CompletedAt, Elapsed, Source, Library -AutoSize | Out-String -Width 200)
    "Total Programs : $($Programs.Count)"
    "Processed      : $($Results.Count)/$($Programs.Count)"
    "Success        : $SuccessCount"
    "Warnings       : $WarningCount"
    "Failed         : $FailedCount"
)

$SummaryText | Out-File -FilePath $SummaryFile -Encoding UTF8

Write-Host ""
Write-Host "Summary generated: $SummaryFile" -ForegroundColor Green

$HistoryFile = Join-Path $LogFolder "BulkBuild_History.txt"
$CurrentHistoryEntry = @(
    "============================================================"
    "Run: $(Split-Path -Path $SummaryFile -Leaf)"
    Get-Content -LiteralPath $SummaryFile -Raw
    ""
) -join "`r`n"

$PreviousHistory = ""

if (Test-Path -LiteralPath $HistoryFile -PathType Leaf) {
    $PreviousHistory = Get-Content -LiteralPath $HistoryFile -Raw
}
else {
    $PreviousSummaries = @(
        Get-ChildItem -LiteralPath $LogFolder `
            -Filter "BulkBuild_*.txt" `
            -File |
        Where-Object {
            $_.Name -match '^BulkBuild_[0-9]{8}_[0-9]{6}\.txt$' -and
            $_.FullName -ne $SummaryFile
        } |
        Sort-Object Name -Descending
    )

    $PreviousHistoryEntries = foreach ($File in $PreviousSummaries) {
        "============================================================"
        "Run: $($File.Name)"
        Get-Content -LiteralPath $File.FullName -Raw
        ""
    }

    $PreviousHistory = $PreviousHistoryEntries -join "`r`n"
}

(@($CurrentHistoryEntry, $PreviousHistory) -join "`r`n") |
    Out-File -FilePath $HistoryFile -Encoding UTF8

Write-Host "History updated (newest first): $HistoryFile" -ForegroundColor Green

Remove-OldBulkSummaries `
    -Directory $LogFolder `
    -MaxFiles $MaxLogFiles

if ($ShowNotification) {
    Add-Type -AssemblyName System.Windows.Forms

    $CompletionIcon = [System.Windows.Forms.MessageBoxIcon]::Information

    if ($FailedCount -gt 0) {
        $CompletionIcon = [System.Windows.Forms.MessageBoxIcon]::Warning
    }

    $CompletionMessage = @"
Bulk compilation completed.

Total programs : $($Programs.Count)
Processed      : $($Results.Count)/$($Programs.Count)
Started        : $($BulkStartedAt.ToString("yyyy-MM-dd HH:mm:ss"))
Completed      : $($BulkCompletedAt.ToString("yyyy-MM-dd HH:mm:ss"))
Elapsed        : $BulkElapsedTime
Successful     : $SuccessCount
Warnings       : $WarningCount
Failed         : $FailedCount
Summary log    : $SummaryFile
"@

    [System.Windows.Forms.MessageBox]::Show(
        $CompletionMessage,
        "Bulk Compile Summary",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        $CompletionIcon
    ) | Out-Null
}

if ($FailedCount -gt 0) {
    $FailureMessage = "Bulk compilation completed with $FailedCount failed program(s). Summary: $SummaryFile"

    if ($ThrowOnFailure) {
        throw $FailureMessage
    }

    Write-Warning $FailureMessage
}

return