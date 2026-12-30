param(
    [Parameter(Mandatory = $true)]
    [string]$SourceFile
)

$ErrorActionPreference = "Stop"

# ==========================================
# GENERAL CONFIGURATION
# ==========================================

$JclLibrary   = "Z10791.VEGA2T.JCL"
$LogDirectory = Join-Path $PSScriptRoot "logs"
$MaxLogFiles  = 10

# ==========================================
# PROGRAM TYPE CONFIGURATION
# ==========================================

$ProgramConfig = @{

    "COBOL" = @{
        SourceLibrary = "Z10791.VEGA2T.COBOL"
        CompilerJcl   = "COMPCOB"
        Enabled       = $true
    }

    "COBOL-DB2" = @{
        SourceLibrary = "Z10791.VEGA2T.COBDB2"
        CompilerJcl   = "COMPDB2"
        Enabled       = $true
    }

    "COBOL-CICS" = @{
        SourceLibrary = "Z10791.VEGA2T.COBCICS"
        CompilerJcl   = "COMPCICS"
        Enabled       = $false
    }

    "CICS-DB2" = @{
        SourceLibrary = "Z10791.VEGA2T.CICSDB2"
        CompilerJcl   = "COMPCDB2"
        Enabled       = $false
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

    $Response = & zowe.cmd @Arguments 2>&1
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

# ==========================================
# FUNCTION: DETECT COBOL PROGRAM TYPE
# ==========================================

function Get-ProgramType {

    param(
        [Parameter(Mandatory = $true)]
        [string]$SourceCode
    )

    # Remove fixed-format COBOL comment lines.
    # Remove inline comments where possible.

    $Lines = $SourceCode -split '\r?\n'

    $FilteredLines = foreach ($Line in $Lines) {

        if ($Line.Length -ge 7 -and
            $Line.Substring(6, 1) -in @("*", "/")) {
            continue
        }

        $Line -replace '\*>.*$', ''
    }

    $CleanSource = $FilteredLines -join "`n"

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
        $TargetMember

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

    if (-not (Test-Path -LiteralPath $LogDirectory)) {

        New-Item -ItemType Directory `
            -Path $LogDirectory `
            -Force | Out-Null
    }

    $LogFile = Join-Path $LogDirectory `
        "${ProgramName}_${JobId}.txt"

    Write-Host ""
    Write-Host "Downloading complete JES job log..."

    $SpoolOutput = & zowe.cmd zos-jobs view all-spool-content `
        $JobId 2>&1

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

    if (-not (Test-Path -LiteralPath $LogDirectory)) {
        return
    }

    # Only delete logs generated by this build script.
    $LogFiles = @(
        Get-ChildItem -LiteralPath $LogDirectory `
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
        [string]$LogFile
    )

    Add-Type -AssemblyName System.Windows.Forms

    $Message = @"
Mainframe Compilation Completed

Program Name : $ProgramName
Program Type : $ProgramType
Job Name     : $JobName
Job ID       : $JobId
Return Code  : $ReturnCode

JES Job Log Generated Successfully!

Log File:
$LogFile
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

    $TargetMember = "$CobolLibrary($ProgramName)"

    $JclDataset = "$JclLibrary($JclMember)"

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
    Write-Host "Program Name : $ProgramName"
    Write-Host "Program Type : $ProgramType"
    Write-Host "Source       : $SourceFile"
    Write-Host "Source PDS   : $CobolLibrary"
    Write-Host "Target       : $TargetMember"
    Write-Host "Compiler JCL : $JclDataset"

    # ==========================================
    # STEP 7: UPLOAD LOCAL SOURCE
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
    # STEP 8: SUBMIT COMPILATION JOB
    # ==========================================

    Write-Host ""
    Write-Host "Submitting compilation job..."

    $SubmitResult = Invoke-ZoweJson -Arguments @(
        "zos-jobs",
        "submit",
        "data-set",
        $JclDataset,
        "--jcl-symbols",
        "PGMNAME=$ProgramName SRCLIB=$CobolLibrary",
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
    # STEP 9: CHECK JOB STATUS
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

    e

        if (-not $JobName) {
            $JobName = $StatusResult.data.jobname
        }
    }

    Write-Host ""
    Write-Host "===================================="
    Write-Host "COMPILATION RESULT"
    Write-Host "===================================="
    Write-Host "Program Name : $ProgramName"
    Write-Host "Program Type : $ProgramType"
    Write-Host "Job Name     : $JobName"
    Write-Host "Job ID       : $JobId"
    Write-Host "Return Code  : $ReturnCode"
    Write-Host "===================================="

    # ==========================================
    # STEP 10: SAVE JES JOB LOG
    # ==========================================

    $SavedLog = Save-JobLog `
        -JobId $JobId `
        -ProgramName $ProgramName

    # ==========================================
    # STEP 11: CLEAN UP OLD LOGS
    # ==========================================

    Remove-OldJobLogs -MaxFiles $MaxLogFiles

    # ==========================================
    # STEP 12: DISPLAY POPUP
    # ==========================================

    Show-BuildNotification `
        -ProgramName $ProgramName `
        -ProgramType $ProgramType `
        -JobName $JobName `
        -JobId $JobId `
        -ReturnCode $ReturnCode `
        -LogFile $g

    # ==========================================
    # STEP 13: VALIDATE RETURN CODE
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