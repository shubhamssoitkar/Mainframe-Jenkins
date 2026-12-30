# Mainframe-Jenkins

Build COBOL programs for IBM z/OS from Windows PowerShell, VS Code, or Jenkins.
Local builds use Zowe CLI. The Jenkins pipeline uploads, compiles, binds, and
runs the COBOL-DB2 programs.

## Repository layout

The fenced tree below keeps its alignment when displayed on GitHub. Build logs
are generated locally and ignored by Git.

```text
.
|-- .gitignore
|-- .vscode/tasks.json
|-- Jenkinsfile
|-- README.md
|-- changedlog.txt
|-- mainframe-environments.json
|-- compile_build/
|   |-- build.ps1
|   |-- build-multiple.ps1
|   |-- bulk_compile_programs.txt
|   |-- config/development.json
|   `-- logs/                 (generated)
`-- src/
    |-- cobol/COPYPS.cbl
    |-- coboldb2/
    |   |-- COBPGM1.cbl
    |   `-- COBPGM2.cbl
    `-- jcl/
        |-- COMPDB2.jcl
        |-- BINDDB2.jcl
        `-- RUNJCL.jcl
```

## 1. Set up your environment

For local builds, install Zowe CLI and configure authentication for your
z/OSMF system. You also need network access and permission to read and update
the required datasets and submit JES jobs.

Environment selection is split across two files:

- `mainframe-environments.json` selects the default environment and maps its
  name to a profile file.
- `compile_build/config/development.json` contains the DEV host, port,
  datasets, DB2 settings, and remote compiler JCL members.

Update the profile with the values for your system. Do not store passwords in
these JSON files.

To add another environment, copy `development.json` to a new profile file,
replace its values, and add its path to `mainframe-environments.json`. For
example:

```json
{
  "activeEnvironment": "DEV",
  "environments": {
    "DEV": "compile_build/config/development.json",
    "PREPROD": "compile_build/config/preprod.json"
  }
}
```

Set `activeEnvironment` to choose the default. For a one-time run, pass
`-EnvironmentName PREPROD` instead. For bulk builds that list full dataset
names, update the `LIBRARY=` entries to match the selected profile.

## 2. Compile one program

### In VS Code

Open a COBOL file and run **Terminal > Run Build Task** (or press
**Ctrl+Shift+B**). The default **Compile COBOL DB2** task builds the active
editor file.

### In PowerShell

From the repository root, run:

```powershell
.\compile_build\build.ps1 -SourceFile .\src\coboldb2\COBPGM1.cbl
```

To use a configured environment other than the default:

```powershell
.\compile_build\build.ps1 `
  -SourceFile .\src\coboldb2\COBPGM1.cbl `
  -EnvironmentName PREPROD
```

The source can be a local `.cbl` file or a Zowe Explorer mainframe path such
as `\zosmf\DATA.SET.NAME\MEMBER.cbl`. The build detects COBOL versus DB2
programs, checks `COPY` dependencies, uploads local source and needed
copybooks, submits the configured compiler JCL member, and reports the JES
job and return code. Mainframe source is read from its PDS and is not uploaded
again.

Local copybooks can be placed in `src/copybooks` as `.cpy`, `.copy`, or
extensionless files. The script checks them against the configured copybook
PDS; it uploads a missing or changed copybook and fails if it is missing both
locally and on the mainframe. This repository supports `COBOL` and
`COBOL-DB2`; CICS build types are not configured.

Return codes through `CC 0004` are accepted; RC 4 can still include compiler
warnings. Higher or abnormal return codes fail the build. Single builds save
the JES spool log in `compile_build/logs/` and show a completion dialog.
Use `-NoNotification` to suppress the dialog.

## 3. Bulk compile

Edit `compile_build/bulk_compile_programs.txt`, then run **Bulk Compile
Mainframe Programs** from **Terminal > Run Task**, or execute:

```powershell
.\compile_build\build-multiple.ps1
```

Use `[GIT]` for local source files and `[MAINFRAME]` for mainframe members.
For example:

```text
[GIT]
COBPGM1
COBPGM2

[MAINFRAME]
LIBRARY=Z10791.VEGA2T.COBOL
CBL0001
CUSTPGM

LIBRARY=Z10791.VEGA2T.COBDB2
BANKDB2
COBPGM1
```

Under `[GIT]`, each name must match one local `.cbl` filename. Under
`[MAINFRAME]`, set `LIBRARY=` before listing programs. Use a full dataset name
or a configured source key such as `COBOL`; a full name must match a source
dataset in the selected environment profile. Blank lines and lines beginning
with `#` are ignored.

Bulk builds compile entries one at a time; they do not bind or run programs.
The summary lists programs in input order (`SrNo` ascending) and includes
return codes, statuses, and timing. It is saved in `compile_build/logs/`, and
the run history is updated in `BulkBuild_History.txt`. Bulk builds do not save
individual JES spool logs.

Summary columns are `SrNo`, `Program`, `StartedAt`, `ReturnCode`, `Status`,
`CompletedAt`, `Elapsed`, `Source`, and `Library`.

| Return code | Bulk status |
|---|---|
| `CC 0000` | Success |
| `CC 0001` through `CC 0004` | Warning |
| Above `CC 0004`, missing return code, or build error | Failed |

Failures produce a warning and summary path by default. Use
`-ThrowOnFailure` when automation needs a terminating error. The completion
popup is off by default; `-ShowNotification` enables it and waits for you to
dismiss it. The script retains the 10 newest timestamped bulk summaries.

## 4. Jenkins pipeline

The Jenkinsfile processes each `src/coboldb2/*.cbl` file. It checks out the
repository, uploads the sources, submits the compile JCL, binds the DB2 plan,
and submits the run JCL. **The run stage executes automatically** after bind.
This differs from the PowerShell bulk build, which only compiles.

To configure Jenkins:

1. Create a Pipeline job using **Pipeline script from SCM** and point it to
   this repository's `Jenkinsfile`.
2. Use a Windows agent with Zowe CLI available.
3. Add a Jenkins **Username with password** credential with ID
   `zosmf-credentials`.
4. Run the job. Set `MAINFRAME_ENVIRONMENT` to a configured environment, or
   leave it blank to use `activeEnvironment`.

The Jenkinsfile has no trigger configured; set up a webhook or SCM polling in
Jenkins if needed. It prints available JES output but does not explicitly parse
JES return codes. Its Zowe commands currently disable certificate validation;
configure a trusted certificate and remove `--reject-unauthorized false` for
production.

## JCL and logs

- `src/jcl/COMPDB2.jcl` is the Jenkins DB2 compile/link template.
- `src/jcl/BINDDB2.jcl` binds the DB2 plan.
- `src/jcl/RUNJCL.jcl` runs the program.

Jenkins renders these local templates with values from the selected profile.
The PowerShell build instead submits a compiler JCL member from the profile's
remote `compilerJcl` dataset. Local templates are not automatically uploaded
to the remote JCL dataset; keep both sets of JCL configured as needed.

Single-build JES spool files and bulk summaries are in `compile_build/logs/`.
Jenkins command and spool output is in the Jenkins build console. The DB2
examples reference `Z10791.ACCOUNT` and `IBMUSER.DEPT`; those tables and
permissions must exist on the target system to run the programs.

### Common issues

- **Environment not found:** check the environment name, mapping, and profile
  JSON path.
- **Bulk dataset not configured:** make `LIBRARY=` match a source dataset in
  the selected profile.
- **Copybook missing:** add it to `src/copybooks` or to the configured copybook
  PDS.
- **Compile return code above 4:** inspect the JES output. Single builds save
  spool logs; bulk summaries contain statuses and return codes only.
- **Bulk popup waiting:** the popup is optional. If you ran with
  `-ShowNotification`, dismiss it to return to the prompt.
