<#
.SYNOPSIS
Builds a COBOL or COBOL-DB2 program on IBM z/OS.

.DESCRIPTION
This script automates one mainframe build from a local Git checkout or a Zowe
Explorer virtual mainframe path. Mainframe settings are loaded from the
profile file selected in mainframe-environments.json or -EnvironmentName.

It performs the following steps:
1. Reads the COBOL source file supplied through -SourceFile.
2. Derives the program name from the source file name.
3. Detects the program type and COPY dependencies in the COBOL source.
4. Selects the appropriate z/OS source PDS and compiler JCL member from
   the selected environment profile JSON.
5. Checks copybook members in the configured copybook PDS and uploads missing or changed
   local copybooks from src\copybooks.
6. Uploads local source code to the mainframe PDS when required.
7. Submits the compilation JCL through Zowe.
8. Waits for the JES job to finish and retrieves its return code.
9. Downloads the complete JES spool to the local logs directory.
10. Removes older generated job logs and shows a Windows build notification.

The configured COBOL and COBOL-DB2 builds upload source to the active
profile's source PDS, submit the configured compiler JCL member, and keep up
to 10 JES logs in the compile_build\logs directory. COBOL-CICS and CICS-DB2
are currently disabled and therefore have no source PDS or JCL member settings
in the PowerShell build.

The script requires Zowe CLI to be installed and available as zowe.cmd.
If the compilation return code is above 4, or the job does not complete
normally, the script exits with status 1.

.PARAMETER SourceFile
The local COBOL source file or Zowe Explorer virtual mainframe source path.
The file name, without its extension, becomes the COBOL program name.

.PARAMETER EnvironmentName
Environment key mapped to a profile file in mainframe-environments.json.
Defaults to activeEnvironment when omitted.

.PARAMETER NoNotification
Suppresses the Windows completion dialog. Used by the bulk build script so
each program can build without waiting for a user to dismiss a popup.

.PARAMETER NoJobLog
Skips saving the individual JES spool log. Used by bulk builds, which save a
consolidated summary after all programs have been processed.

.EXAMPLE
.\compile_build\build.ps1 -SourceFile ".\src\coboldb2\COBPGM1.cbl"

.EXAMPLE
.\compile_build\build.ps1 -SourceFile ".\src\coboldb2\COBPGM1.cbl" -EnvironmentName "DEV"

.NOTES
Run this script from a Windows PowerShell session. Zowe must already be
configured with an active profile or command-line connection capable of
uploading files and submitting JES jobs.
#>

param(
    [Parameter(Mandatory = $true)]
    [string]$SourceFile,

    [string]$EnvironmentName,

    [switch]$NoNotification,

    [switch]$NoJobLog
)

$ErrorActionPreference = "Stop"

# ==========================================
# GENERAL CONFIGURATION
# ==========================================

$BuildFolder = $PSScriptRoot
$ProjectRoot = Split-Path $BuildFolder -Parent
$LogFolder   = Join-Path $BuildFolder "logs"
$CopybookFolder = Join-Path $ProjectRoot "src\copybooks"

$EnvironmentRegistryFile = Join-Path $ProjectRoot "mainframe-environments.json"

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

$ZosmfHost = [string]$EnvironmentConfig.zosmf.host
$ZosmfPort = 0

if (-not [int]::TryParse([string]$EnvironmentConfig.zosmf.port, [ref]$ZosmfPort) -or $ZosmfPort -le 0) {
    throw "z/OSMF port must be a positive integer for environment '$EnvironmentName' in $EnvironmentConfigFile."
}

$JclLibrary = [string]$EnvironmentConfig.libraries.compilerJcl
$CopybookLibrary = [string]$EnvironmentConfig.libraries.copybook

$RequiredEnvironmentValues = [ordered]@{
    "z/OSMF host" = $ZosmfHost
    "compiler JCL PDS" = $JclLibrary
    "copybook PDS" = $CopybookLibrary
    "COBOL source PDS" = $EnvironmentConfig.libraries.source.COBOL
    "COBOL-DB2 source PDS" = $EnvironmentConfig.libraries.source.'COBOL-DB2'
    "COBOL JCL member" = $EnvironmentConfig.jclMembers.COBOL
    "COBOL-DB2 JCL member" = $EnvironmentConfig.jclMembers.'COBOL-DB2'
    "DBRM PDS" = $EnvironmentConfig.libraries.dbrm
    "DCLGEN PDS" = $EnvironmentConfig.libraries.dclgen
    "load PDS" = $EnvironmentConfig.libraries.load
    "public load library" = $EnvironmentConfig.libraries.publicLoad
    "compiler library" = $EnvironmentConfig.libraries.compiler
    "CEE runtime library" = $EnvironmentConfig.libraries.ceeRun
    "CEE runtime 2 library" = $EnvironmentConfig.libraries.ceeRun2
    "CEE link-edit libraries" = $EnvironmentConfig.libraries.ceeLinkEx
    "CEE link-edit library" = $EnvironmentConfig.libraries.ceeLinkEd
    "DB2 exit library" = $EnvironmentConfig.libraries.db2Exit
    "DB2 load library" = $EnvironmentConfig.libraries.db2Load
    "DB2 load 2 library" = $EnvironmentConfig.libraries.db2Load2
    "DB2 subsystem" = $EnvironmentConfig.db2.subsystem
    "DB2 plan" = $EnvironmentConfig.db2.plan
}
$MissingEnvironmentValues = @(
    $RequiredEnvironmentValues.GetEnumerator() |
        Where-Object { [string]::IsNullOrWhiteSpace([string]$_.Value) } |
        ForEach-Object { $_.Key }
)

if ($MissingEnvironmentValues.Count -gt 0) {
    throw "Environment '$EnvironmentName' is missing settings: $($MissingEnvironmentValues -join ', ') in $EnvironmentConfigFile."
}

$MaxLogFiles = 10

function Format-ElapsedTime {

    param(
        [Parameter(Mandatory = $true)]
        [TimeSpan]$Elapsed
    )

    $Hours = [int][Math]::Floor($Elapsed.TotalHours)
    return "{0:00}:{1:00}:{2:00}" -f $Hours, $Elapsed.Minutes, $Elapsed.Seconds
}

# ==========================================
# PROGRAM TYPE CONFIGURATION
# ==========================================

$ProgramConfig = @{

    "COBOL" = @{
        SourceLibrary = $EnvironmentConfig.libraries.source.COBOL
        CompilerJcl   = $EnvironmentConfig.jclMembers.COBOL
        Enabled       = $true
    }

    "COBOL-DB2" = @{
        SourceLibrary = $EnvironmentConfig.libraries.source.'COBOL-DB2'
        CompilerJcl   = $EnvironmentConfig.jclMembers.'COBOL-DB2'
        Enabled       = $true
    }

    "COBOL-CICS" = @{
        Enabled = $false
    }

    "CICS-DB2" = @{
        Enabled = $false
    }
}

# ==========================================
# FUNCTION: EXECUTE ZOWE JSON COMMAND
# ==========================================

function Invoke-ZoweJson {

    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    $Response = & zowe.cmd @Arguments `
        --host $ZosmfHost `
        --port $ZosmfPort 2>&1
    $ExitCode = $LASTEXITCODE

    if ($ExitCode -ne 0) {
        throw "Zowe command failed: $($Response -join ' ')"
    }

    $JsonText = $Response -join "`n"

    try {
        $Result = $JsonText | ConvertFrom-Json
    }
    catch {
        throw "Invalid JSON returned by Zowe: $JsonText"
    }

    if ($Result.success -ne $true) {
        throw "Zowe reported an error: $JsonText"
    }

    return $Result
}

function Remove-CobolComments {

    param(
        [Parameter(Mandatory = $true)]
        [string]$SourceCode
    )

    $Lines = $SourceCode -split '\r?\n'

    $FilteredLines = foreach ($Line in $Lines) {

        if ($Line.Length -ge 7 -and
            $Line.Substring(6, 1) -in @("*", "/")) {
            continue
        }

        $Line -replace '\*>.*$', ''
    }

    return ($FilteredLines -join "`n")
}

function Get-CopybookNames {

    param(
        [Parameter(Mandatory = $true)]
        [string]$SourceCode
    )

    $CleanSource = Remove-CobolComments -SourceCode $SourceCode
    $SingleQuote = [char]39
    $StringPattern = '"(?:[^"]|"")*"' + '|' + [string]$SingleQuote +
        "(?:[^$SingleQuote]|$SingleQuote$SingleQuote)*" +
        [string]$SingleQuote
    $ScanSource = [regex]::Replace(
        $CleanSource,
        $StringPattern,
        [System.Text.RegularExpressions.MatchEvaluator]{
            param($StringMatch)

            $Prefix = $CleanSource.Substring(0, $StringMatch.Index)

            if ($Prefix -match '(?i)\bCOPY\s*$') {
                return $StringMatch.Value
            }

            return (" " * $StringMatch.Length)
        }
    )
    $Pattern = '(?i)\bCOPY\s+(?:"([^"]+)"|''([^'']+)''|([A-Z@#$][A-Z0-9@#$]*))'
    $Names = @()

    foreach ($Match in [regex]::Matches($ScanSource, $Pattern)) {

        $Name = $Match.Groups[1].Value

        if (-not $Name) {
            $Name = $Match.Groups[2].Value
        }

        if (-not $Name) {
            $Name = $Match.Groups[3].Value
        }

        $Name = $Name.Trim().ToUpperInvariant()

        if ($Name -cnotmatch '^[A-Z@#$][A-Z0-9@#$]{0,7}$') {
            throw "Invalid copybook member name: $Name"
        }

        if ($Names -notcontains $Name) {
            $Names += $Name
        }
    }

    return $Names
}

function Find-LocalCopybook {

    param(
        [Parameter(Mandatory = $true)]
        [string]$MemberName
    )

    if (-not (Test-Path -LiteralPath $CopybookFolder -PathType Container)) {
        return $null
    }

    $Matches = @(
        Get-ChildItem -LiteralPath $CopybookFolder -File -Recurse |
        Where-Object {
            $_.BaseName -ieq $MemberName -and
            ($_.Extension -eq "" -or $_.Extension -in @(".cpy", ".copy"))
        }
    )

    if ($Matches.Count -gt 1) {
        throw "Multiple local files found for copybook $MemberName under $CopybookFolder"
    }

    if ($Matches.Count -eq 0) {
        return $null
    }

    return $Matches[0]
}

function Get-CopybookMemberContent {

    param(
        [Parameter(Mandatory = $true)]
        [string]$MemberName
    )

    $TargetMember = "$CopybookLibrary($MemberName)"
    $Response = & zowe.cmd zos-files view data-set `
        $TargetMember `
        --host $ZosmfHost `
        --port $ZosmfPort 2>&1
    $ExitCode = $LASTEXITCODE

    if ($ExitCode -ne 0) {

        $ErrorText = $Response -join " "

        if ($ErrorText -match '(?i)(404|not found|does not exist|no such)') {
            return $null
        }

        throw "Unable to check copybook member ${TargetMember}: $ErrorText"
    }

    return ($Response -join "`n")
}

function Normalize-CobolText {

    param(
        [Parameter(Mandatory = $true)]
        [string]$Text
    )

    $NormalizedText = $Text -replace "`r`n?", "`n"
    $Lines = $NormalizedText -split "`n" |
        ForEach-Object { $_.TrimEnd() }

    return (($Lines -join "`n").TrimEnd([char]10))
}

# ==========================================
# FUNCTION: DETECT COBOL PROGRAM TYPE
# ==========================================

function Get-ProgramType {

    param(
        [Parameter(Mandatory = $true)]
        [string]$SourceCode
    )

    $CleanSource = Remove-CobolComments -SourceCode $SourceCode

    $HasSQL = $CleanSource -match '(?i)\bEXEC\s+SQL\b'
    $HasCICS = $CleanSource -match '(?i)\bEXEC\s+CICS\b'

    if ($HasSQL -and $HasCICS) {
        return "CICS-DB2"
    }

    if ($HasSQL) {
        return "COBOL-DB2"
    }

    if ($HasCICS) {
        return "COBOL-CICS"
    }

    return "COBOL"
}

# ==========================================
# FUNCTION: READ MAINFRAME SOURCE
# ==========================================

function Get-MainframeSource {

    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetMember
    )

    Write-Host "Reading source from mainframe..."
    Write-Host "Member: $TargetMember"

    # Read COBOL source directly as text
    $SourceResponse = & zowe.cmd zos-files view data-set `
        $TargetMember `
        --host $ZosmfHost `
        --port $ZosmfPort

    $ExitCode = $LASTEXITCODE

    if ($ExitCode -ne 0) {
        throw "Unable to read mainframe source: $TargetMember"
    }

    # Combine all source lines into a single string
    $SourceCode = $SourceResponse -join "`n"

    if ([string]::IsNullOrWhiteSpace($SourceCode)) {
        throw "Mainframe source is empty: $TargetMember"
    }

    Write-Host "SUCCESS: Mainframe source retrieved." `
        -ForegroundColor Green

    return $SourceCode
}

# ==========================================
# FUNCTION: SAVE COMPLETE JES JOB LOG
# ==========================================

function Save-JobLog {

    param(
        [Parameter(Mandatory = $true)]
        [string]$JobId,

        [Parameter(Mandatory = $true)]
        [string]$ProgramName
    )

    if (-not (Test-Path -LiteralPath $LogFolder)) {

        New-Item -ItemType Directory `
            -Path $LogFolder `
            -Force | Out-Null
    }

    $LogFile = Join-Path $LogFolder `
        "${ProgramName}_${JobId}.txt"

    Write-Host ""
    Write-Host "Downloading complete JES job log..."

    $SpoolOutput = & zowe.cmd zos-jobs view all-spool-content `
        $JobId `
        --host $ZosmfHost `
        --port $ZosmfPort 2>&1

    $SpoolExitCode = $LASTEXITCODE

    if ($SpoolExitCode -ne 0) {
        throw "Unable to retrieve JES spool: $($SpoolOutput -join ' ')"
    }

    if (-not $SpoolOutput) {
        throw "No JES spool output returned for $JobId"
    }

    $SpoolOutput |
        Out-File -LiteralPath $LogFile -Encoding UTF8

    Write-Host "SUCCESS: Job log saved." `
        -ForegroundColor Green

    Write-Host "Log File: $LogFile"

    return $LogFile
}

# ==========================================
# FUNCTION: CLEAN UP OLD JOB LOGS
# ==========================================

function Remove-OldJobLogs {

    param(
        [int]$MaxFiles = 10
    )

    if (-not (Test-Path -LiteralPath $LogFolder)) {
        return
    }

    # Only delete logs generated by this build script.
    $LogFiles = @(
        Get-ChildItem -LiteralPath $LogFolder `
            -Filter "*.txt" `
            -File |
        Where-Object {
            $_.Name -match '^[A-Z@#$][A-Z0-9@#$]{0,7}_JOB\d+\.txt$'
        } |
        Sort-Object LastWriteTime -Descending
    )

    if ($LogFiles.Count -le $MaxFiles) {
        return
    }

    $OldLogs = $LogFiles | Select-Object -Skip $MaxFiles

    foreach ($Log in $OldLogs) {

        Remove-Item -LiteralPath $Log.FullName -Force

        Write-Host "Deleted old job log: $($Log.Name)" `
            -ForegroundColor Yellow
    }

    Write-Host "Log cleanup completed." `
        -ForegroundColor Green
}

# ==========================================
# FUNCTION: DISPLAY BUILD NOTIFICATION
# ==========================================

function Show-BuildNotification {

    param(
        [string]$ProgramName,
        [string]$ProgramType,
        [string]$JobName,
        [string]$JobId,
        [string]$ReturnCode,
        [string]$LogFile,
        [string]$LogHandlingError,
        [datetime]$StartedAt,
        [datetime]$CompletedAt,
        [string]$ElapsedTime
    )

    Add-Type -AssemblyName System.Windows.Forms

    $LogDetails = "JES Job Log was not saved."

    if ($LogFile) {
        $LogDetails = @"
JES Job Log Generated Successfully!

Log File:
$LogFile
"@
    }

    if ($LogHandlingError) {
        $LogDetails += "`n`nLog handling error:`n$LogHandlingError"
    }

    $Message = @"
Mainframe Compilation Completed

Program Name : $ProgramName
Program Type : $ProgramType
Job Name     : $JobName
Job ID       : $JobId
Return Code  : $ReturnCode
Started      : $($StartedAt.ToString("yyyy-MM-dd HH:mm:ss"))
Completed    : $($CompletedAt.ToString("yyyy-MM-dd HH:mm:ss"))
Elapsed      : $ElapsedTime

$LogDetails
"@

    $Icon = [System.Windows.Forms.MessageBoxIcon]::Warning

    if ($ReturnCode -match '^CC\s+0*([0-9]+)$') {

        if ([int]$Matches[1] -le 4) {
            $Icon = [System.Windows.Forms.MessageBoxIcon]::Information
        }
    }

    [System.Windows.Forms.MessageBox]::Show(
        $Message,
        "Mainframe Build",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        $Icon
    ) | Out-Null
}

# ==========================================
# MAIN BUILD PROCESS
# ==========================================

try {

    # ==========================================
    # STEP 1: IDENTIFY PROGRAM
    # ==========================================

    $SourceFile = $SourceFile.Trim()

    $NormalizedSource = $SourceFile.Replace("/", "\")

    $ProgramName = [System.IO.Path]::GetFileNameWithoutExtension(
        $NormalizedSource
    ).ToUpperInvariant()

    if ($ProgramName -cnotmatch '^[A-Z@#$][A-Z0-9@#$]{0,7}$') {
        throw "Invalid COBOL program name: $ProgramName"
    }

    # ==========================================
    # STEP 2: IDENTIFY SOURCE LOCATION
    # ==========================================

    $IsLocalFile = Test-Path -LiteralPath $SourceFile -PathType Leaf

    $IsMainframeFile = $false
    $ActualLibrary = $null

    # Zowe Explorer virtual path:
    # \zosmf\DATA.SET.NAME\MEMBER.cbl

    if ($NormalizedSource -match `
        '^\\zosmf\\([A-Z0-9@#$.-]+)\\[^\\]+$') {

        $IsMainframeFile = $true
        $ActualLibrary = $Matches[1].ToUpperInvariant()
    }

    if (-not $IsLocalFile -and -not $IsMainframeFile) {
        throw "Source file not found or unsupported: $SourceFile"
    }

    # ==========================================
    # STEP 3: READ SOURCE CODE
    # ==========================================

    if ($IsLocalFile) {

        Write-Host "Source Type: LOCAL / GIT"

        $SourceCode = Get-Content `
            -LiteralPath $SourceFile `
            -Raw
    }
    else {

        Write-Host "Source Type: MAINFRAME"

        $ActualMember = "$ActualLibrary($ProgramName)"

        $SourceCode = Get-MainframeSource `
            -TargetMember $ActualMember
    }

    if ([string]::IsNullOrWhiteSpace($SourceCode)) {
        throw "COBOL source is empty."
    }

    # ==========================================
    # STEP 4: DETECT PROGRAM TYPE
    # ==========================================

    $ProgramType = Get-ProgramType -SourceCode $SourceCode

    Write-Host "Detected Program Type: $ProgramType"

    # ==========================================
    # STEP 5: SELECT SOURCE LIBRARY AND COMPILER
    # ==========================================

    if (-not $ProgramConfig.ContainsKey($ProgramType)) {
        throw "Unsupported program type: $ProgramType"
    }

    $Config = $ProgramConfig[$ProgramType]

    if (-not $Config.Enabled) {
        throw "Compiler not configured yet for: $ProgramType"
    }

    $CobolLibrary = $Config.SourceLibrary

    $JclMember = $Config.CompilerJcl

    if (
        [string]::IsNullOrWhiteSpace([string]$CobolLibrary) -or
        [string]::IsNullOrWhiteSpace([string]$JclMember)
    ) {
        throw "Source PDS or compiler JCL member is not configured for program type '$ProgramType' in environment '$EnvironmentName'."
    }

    $TargetMember = "$CobolLibrary($ProgramName)"

    $JclDataset = "$JclLibrary($JclMember)"
    $JclSymbols = @(
        "PGMNAME=$ProgramName"
        "SRCLIB=$CobolLibrary"
        "COPYLIB=$($EnvironmentConfig.libraries.copybook)"
        "DBRMLIB=$($EnvironmentConfig.libraries.dbrm)"
        "DCLGEN=$($EnvironmentConfig.libraries.dclgen)"
        "LOADLIB=$($EnvironmentConfig.libraries.load)"
        "ZXPLOAD=$($EnvironmentConfig.libraries.publicLoad)"
        "COMPILER=$($EnvironmentConfig.libraries.compiler)"
        "CEERUN=$($EnvironmentConfig.libraries.ceeRun)"
        "CEE2=$($EnvironmentConfig.libraries.ceeRun2)"
        "CEELKEX=$($EnvironmentConfig.libraries.ceeLinkEx)"
        "CEELKED=$($EnvironmentConfig.libraries.ceeLinkEd)"
        "DB2EXIT=$($EnvironmentConfig.libraries.db2Exit)"
        "DB2LOAD=$($EnvironmentConfig.libraries.db2Load)"
        "DB2LOD2=$($EnvironmentConfig.libraries.db2Load2)"
        "DB2SSID=$($EnvironmentConfig.db2.subsystem)"
        "DB2PLAN=$($EnvironmentConfig.db2.plan)"
    ) -join " "

    # ==========================================
    # STEP 6: VALIDATE MAINFRAME LIBRARY
    # ==========================================

    if ($IsMainframeFile -and -not $IsLocalFile) {

        if ($ActualLibrary -ne $CobolLibrary) {

            throw @"
Source library mismatch.

Program Type     : $ProgramType
Actual Library   : $ActualLibrary
Expected Library : $CobolLibrary

Move the program to the correct library or
update the program configuration.
"@
        }
    }

    Write-Host ""
    Write-Host "===================================="
    Write-Host "MAINFRAME BUILD"
    Write-Host "===================================="
    Write-Host "Environment  : $EnvironmentName"
    Write-Host "z/OSMF       : ${ZosmfHost}:$ZosmfPort"
    Write-Host "Program Name : $ProgramName"
    Write-Host "Program Type : $ProgramType"
    Write-Host "Source       : $SourceFile"
    Write-Host "Source PDS   : $CobolLibrary"
    Write-Host "Copybook PDS : $CopybookLibrary"
    Write-Host "Target       : $TargetMember"
    Write-Host "Compiler JCL : $JclDataset"

    # ==========================================
    # STEP 7: RESOLVE COPYBOOK DEPENDENCIES
    # ==========================================

    $CopybookNames = @(Get-CopybookNames -SourceCode $SourceCode)

    if ($CopybookNames.Count -eq 0) {
        Write-Host "No COPY dependencies found."
    }
    else {
        Write-Host ""
        Write-Host "Checking $($CopybookNames.Count) copybook dependency(s)..."

        foreach ($CopybookName in $CopybookNames) {

            $LocalCopybook = Find-LocalCopybook -MemberName $CopybookName
            $RemoteCopybookContent = Get-CopybookMemberContent `
                -MemberName $CopybookName

            if ($null -eq $RemoteCopybookContent) {

                if ($null -eq $LocalCopybook) {
                    throw "Copybook $CopybookName is missing from $CopybookLibrary and $CopybookFolder."
                }

                Write-Host "Copybook $CopybookName is missing from $CopybookLibrary; uploading."
                $CopybookTarget = "$CopybookLibrary($CopybookName)"

                $CopybookUploadResult = Invoke-ZoweJson -Arguments @(
                    "zos-files",
                    "upload",
                    "file-to-data-set",
                    $LocalCopybook.FullName,
                    $CopybookTarget,
                    "--response-format-json"
                )
            }
            elseif ($null -eq $LocalCopybook) {
                Write-Host "Copybook $CopybookName exists in $CopybookLibrary; no local copy to compare."
            }
            else {
                $LocalCopybookContent = Get-Content `
                    -LiteralPath $LocalCopybook.FullName `
                    -Raw

                if ((Normalize-CobolText -Text $LocalCopybookContent) -ceq
                    (Normalize-CobolText -Text $RemoteCopybookContent)) {
                    Write-Host "Copybook $CopybookName is current; skipping upload."
                }
                else {
                    Write-Host "Copybook $CopybookName changed; uploading update."
                    $CopybookTarget = "$CopybookLibrary($CopybookName)"

                    $CopybookUploadResult = Invoke-ZoweJson -Arguments @(
                        "zos-files",
                        "upload",
                        "file-to-data-set",
                        $LocalCopybook.FullName,
                        $CopybookTarget,
                        "--response-format-json"
                    )
                }
            }
        }
    }

    # ==========================================
    # STEP 8: UPLOAD LOCAL SOURCE
    # ==========================================

    if ($IsLocalFile) {

        Write-Host ""
        Write-Host "Uploading COBOL source..."

        $UploadResult = Invoke-ZoweJson -Arguments @(
            "zos-files",
            "upload",
            "file-to-data-set",
            $SourceFile,
            $TargetMember,
            "--response-format-json"
        )

        Write-Host "SUCCESS: Source uploaded to PDS." `
            -ForegroundColor Green
    }
    else {

        Write-Host ""
        Write-Host "Mainframe source detected."
        Write-Host "Skipping upload."
    }

    # ==========================================
    # STEP 9: SUBMIT COMPILATION JOB
    # ==========================================

    Write-Host ""
    Write-Host "Submitting compilation job..."

    $CompileStartedAt = Get-Date
    $CompileStopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    $SubmitResult = Invoke-ZoweJson -Arguments @(
        "zos-jobs",
        "submit",
        "data-set",
        $JclDataset,
        "--jcl-symbols",
        $JclSymbols,
        "--wait-for-output",
        "--response-format-json"
    )

    $Job = $SubmitResult.data

    $JobId = $Job.jobid
    $JobName = $Job.jobname
    $ReturnCode = $Job.retcode

    if (-not $JobId) {
        throw "Job ID not found in Zowe response."
    }

    # ==========================================
    # STEP 10: CHECK JOB STATUS
    # ==========================================

    if (-not $ReturnCode) {

        $StatusResult = Invoke-ZoweJson -Arguments @(
            "zos-jobs",
            "view",
            "job-status-by-jobid",
            $JobId,
            "--response-format-json"
        )

        $ReturnCode = $StatusResult.data.retcode


        if (-not $JobName) {
            $JobName = $StatusResult.data.jobname
        }
    }

    $CompileStopwatch.Stop()
    $CompileCompletedAt = Get-Date
    $CompileElapsedTime = Format-ElapsedTime -Elapsed $CompileStopwatch.Elapsed

    Write-Host ""
    Write-Host "===================================="
    Write-Host "COMPILATION RESULT"
    Write-Host "===================================="
    Write-Host "Program Name : $ProgramName"
    Write-Host "Program Type : $ProgramType"
    Write-Host "Job Name     : $JobName"
    Write-Host "Job ID       : $JobId"
    Write-Host "Return Code  : $ReturnCode"
    Write-Host "Started      : $($CompileStartedAt.ToString('yyyy-MM-dd HH:mm:ss'))"
    Write-Host "Completed    : $($CompileCompletedAt.ToString('yyyy-MM-dd HH:mm:ss'))"
    Write-Host "Elapsed      : $CompileElapsedTime"
    Write-Host "===================================="

    # ==========================================
    # STEP 11: SAVE JES JOB LOG
    # ==========================================

    $SavedLog = $null
    $LogHandlingError = $null

    if (-not $NoJobLog) {
        try {
            $SavedLog = Save-JobLog `
                -JobId $JobId `
                -ProgramName $ProgramName

            # ==========================================
            # STEP 12: CLEAN UP OLD LOGS
            # ==========================================

            Remove-OldJobLogs -MaxFiles $MaxLogFiles
        }
        catch {
            $LogHandlingError = $_.Exception.Message
            Write-Host "WARNING: Log handling failed: $LogHandlingError" `
                -ForegroundColor Yellow
        }
    }

    # ==========================================
    # STEP 13: DISPLAY POPUP
    # ==========================================

    if (-not $NoNotification) {
        Show-BuildNotification `
            -ProgramName $ProgramName `
            -ProgramType $ProgramType `
            -JobName $JobName `
            -JobId $JobId `
            -ReturnCode $ReturnCode `
            -LogFile $SavedLog `
            -LogHandlingError $LogHandlingError `
            -StartedAt $CompileStartedAt `
            -CompletedAt $CompileCompletedAt `
            -ElapsedTime $CompileElapsedTime
    }

    if ($LogHandlingError) {
        throw "Compilation completed, but log handling failed: $LogHandlingError"
    }

    # ==========================================
    # STEP 14: VALIDATE RETURN CODE
    # ==========================================

    if ($ReturnCode -match '^CC\s+0*([0-9]+)$') {

        $RC = [int]$Matches[1]

        if ($RC -le 4) {

            Write-Host ""
            Write-Host "SUCCESS: $ProgramName compiled with RC=$RC" `
                -ForegroundColor Green
        }
        else {

            throw "Compilation failed with RC=$RC"
        }
    }
    else {

        throw "Job did not complete normally: $ReturnCode"
    }

}
catch {

    Write-Host ""
    Write-Host "FAILED: $($_.Exception.Message)" `
        -ForegroundColor Red

    exit 1
}