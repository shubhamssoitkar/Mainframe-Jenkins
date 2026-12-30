# Mainframe-Jenkins

This repository demonstrates a Windows-based Jenkins CI/CD pipeline for COBOL-DB2 programs. It uploads COBOL source to IBM z/OS, submits compile, bind, and run JCL through IBM Z Open Editor/Zowe, and displays the JES output for each job.

## Repository contents

Mainframe-Jenkins/
├── Jenkinsfile                 # Jenkins declarative pipeline
├── compile_build/
│   └── build.ps1               # Local/VS Code PowerShell build
├── src/
│   ├── coboldb2/
│   │   ├── COBPGM1.cbl         # DB2 account report
│   │   └── COBPGM2.cbl         # DB2 department report
│   └── jcl/
│       ├── COMPDB2.jcl         # Compile and link JCL
│       ├── BINDDB2.jcl         # DB2 bind JCL
│       └── RUNJCL.jcl          # DB2 run JCL
├── logs/                       # Saved JES job logs
└── .vscode/tasks.json          # VS Code build task

## How the Jenkins pipeline works

The pipeline uses a Jenkins agent running on Windows and performs these stages:

1. **Checkout** - checks out the repository.
2. **Upload COBOL Sources** - finds `src/coboldb2/*.cbl` and uploads each file to `Z10791.CBL(<PROGRAM>)`.
3. **Compile Programs** - replaces `&PGMNAME` in `COMPDB2.jcl`, submits the temporary JCL, and returns all JES spool output.
4. **Bind Programs** - creates the DB2 package and plan association using `BINDDB2.jcl`.
5. **Run Programs** - submits `RUNJCL.jcl` to execute each compiled program.

The pipeline processes every `.cbl` file in `src/coboldb2`, using the file name as the COBOL program name. For example, `COBPGM1.cbl` becomes member `COBPGM1`.

## Jenkins prerequisites

The Jenkins agent must provide:

- Windows with PowerShell
- Jenkins Git support
- Zowe CLI with the `zowe` command available in `PATH`
- Network access to the z/OSMF host
- Permission to access the configured PDSs and submit jobs

The Jenkins credential and z/OS values are defined in `Jenkinsfile`:

| Setting | Current value |
|---|---|
| Credential ID | `zosmf-credentials` |
| z/OSMF host | `204.90.115.200` |
| z/OSMF port | `10443` |
| COBOL source PDS | `Z10791.CBL` |
| Load library | `Z10791.LOAD` |
| DB2 plan | `Z10791` |
| DB2 subsystem | `DBDG` |

The pipeline uses the Jenkins **Username with password** credential type for z/OSMF authentication. Create the credential before running the pipeline:

1. Open **Jenkins > Manage Jenkins > Credentials**.
2. Select the appropriate domain and choose **Add Credentials**.
3. Select **Username with password**.
4. Set the credential ID to `zosmf-credentials`.
5. Enter the authorized z/OSMF user and password.

The pipeline intentionally disables Zowe certificate verification with `--reject-unauthorized false`. For a production Jenkins environment, configure a trusted certificate and remove this option.

## Configure the Jenkins job

1. Create a **Pipeline** job in Jenkins.
2. Set **Pipeline definition** to **Pipeline script from SCM**.
3. Select Git and enter `https://github.com/shubhamssoitkar/Mainframe-Jenkins.git`.
4. Set the branch or branch specifier to the desired branch.
5. Set the Jenkinsfile path to `Jenkinsfile`.
6. Ensure the credential and z/OS values match the target system.
7. Run **Build Now**.

The pipeline generates temporary files named `COMPDB2_<PROGRAM>.jcl`, `BINDDB2_<PROGRAM>.jcl`, and `RUNJCL_<PROGRAM>.jcl`, then deletes them after submission.

## Local VS Code build

The repository also includes `compile_build/build.ps1` and a default VS Code build task in `.vscode/tasks.json`.

Requirements:

- Windows PowerShell
- Zowe CLI
- Zowe configuration or command environment that exposes `zowe.cmd`
- Access to the PDSs configured in `build.ps1`

Open a COBOL file and run **Terminal > Run Build Task**, or execute:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass `
  -File .\compile_build\build.ps1 `
  -SourceFile .\src\coboldb2\COBPGM1.cbl
```

`compile_build/build.ps1` detects COBOL-DB2 source, uploads it to `Z10791.VEGA2T.COBDB2`, submits `Z10791.VEGA2T.JCL(COMPDB2)`, saves the JES spool output in `compile_build/logs/`, and retains at most 10 generated log files. It reports when the compile job starts and completes, and its elapsed time, in the console and completion dialog.

### Bulk build

Run the **Bulk Compile Mainframe Programs** task (bound to `Ctrl+Alt+Shift+M`) to process the entries in `compile_build/bulk_compile_programs.txt`. Add one program name per line under `[GIT]` for a local `.cbl` file, or under `[MAINFRAME]` after setting `LIBRARY=<source PDS>` for mainframe source members. Local source files are searched by name under the repository; mainframe entries are read from the specified PDS. The console and saved summaries include bulk start/end times and elapsed time, plus start/end times and elapsed time for each program. When all entries are processed, a dialog shows the overall duration and success, warning, and failure counts. The bulk runner saves per-run summaries in `compile_build/logs/` and refreshes `BulkBuild_History.txt` with the newest run at the top, followed by earlier runs.

The configured `[GIT]` entries must have matching `.cbl` files in this checkout; entries without a local source are reported as failed. Each program is built using the same logic as the single-program script.

## Current COBOL programs

### COBPGM1

`COBPGM1.cbl` reads account rows from `Z10791.ACCOUNT`, calculates a total balance, and prints an account report.

### COBPGM2

`COBPGM2.cbl` reads department rows from `IBMUSER.DEPT` and prints department details and a department count.

## JCL customization

Update these files when the target mainframe environment differs:

- `src/jcl/COMPDB2.jcl`
  - compiler and link libraries
  - COBOL source PDS
  - DBRM library
  - load PDS
- `src/jcl/BINDDB2.jcl`
  - DB2 subsystem, load libraries, DBRM library, bind plan, and member
- `src/jcl/RUNJCL.jcl`
  - DB2 subsystem, load libraries, plan, and program name

The Jenkins pipeline substitutes `&PGMNAME` in each JCL template. Program names must match the COBOL `PROGRAM-ID` and have no spaces.

## Logs

JES spool logs saved by `compile_build/build.ps1` are stored in `compile_build/logs/`. Jenkins prints spool output directly in the build console because the pipeline submits jobs with `--view-all-spool-content`.
