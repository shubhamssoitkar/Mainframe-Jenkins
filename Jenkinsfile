def compilationResults = []


def readJsonFile(String filePath) {
    return readJSON(
        file: filePath,
        returnPojo: true
    )
}


def loadEnvironmentConfiguration(String requestedEnvironmentName) {

    def configuration = readJsonFile('mainframe-environments.json')

    def environmentName = requestedEnvironmentName?.trim()

    if (!environmentName) {
        environmentName = configuration.activeEnvironment?.toString()
    }

    if (!environmentName || !(environmentName ==~ /[A-Za-z0-9_-]+/)) {
        error(
            'Invalid or missing environment name. ' +
            'Set activeEnvironment in mainframe-environments.json ' +
            'or provide MAINFRAME_ENVIRONMENT.'
        )
    }

    def profilePath =
        configuration.environments[environmentName]?.toString()

    if (!profilePath) {
        def availableEnvironments =
            configuration.environments.keySet().join(', ')

        error(
            "Environment '${environmentName}' is not configured " +
            "in mainframe-environments.json. " +
            "Available environments: ${availableEnvironments}"
        )
    }

    def environment = readJsonFile(profilePath)

    def libraries = environment.libraries

    def requiredValues = [
        'z/OSMF host': environment.zosmf?.host,
        'z/OSMF port': environment.zosmf?.port,
        'COBOL source PDS': libraries?.source?.COBOL,
        'Jenkins source PDS': libraries?.jenkinsSource,
        'copybook PDS': libraries?.copybook,
        'DBRM PDS': libraries?.dbrm,
        'DCLGEN PDS': libraries?.dclgen,
        'load PDS': libraries?.load,
        'public load library': libraries?.publicLoad,
        'compiler library': libraries?.compiler,
        'CEE runtime library': libraries?.ceeRun,
        'CEE runtime 2 library': libraries?.ceeRun2,
        'CEE link-edit libraries':
            libraries?.ceeLinkEx && libraries?.ceeLinkEd,
        'DB2 exit library': libraries?.db2Exit,
        'DB2 load libraries':
            libraries?.db2Load && libraries?.db2Load2,
        'DB2 subsystem': environment.db2?.subsystem,
        'DB2 plan': environment.db2?.plan
    ]

    def missingValues = requiredValues.findAll { key, value ->
        !value
    }.keySet()

    if (missingValues) {
        error(
            "Environment '${environmentName}' is missing settings: " +
            "${missingValues.join(', ')}"
        )
    }

    return [
        name: environmentName,
        settings: environment
    ]
}


def jclConfigurationValues(settings) {

    def libraries = settings.libraries

    return [
        LOADLIB: libraries.load,
        COMPILER: libraries.compiler,
        CEERUN: libraries.ceeRun,
        CEE2: libraries.ceeRun2,
        DB2EXIT: libraries.db2Exit,
        DB2LOAD: libraries.db2Load,
        DBRMLIB: libraries.dbrm,
        JENKINS_SOURCE: libraries.jenkinsSource,
        CEELKEX: libraries.ceeLinkEx,
        CEELKED: libraries.ceeLinkEd,
        DCLGEN: libraries.dclgen,
        COPYLIB: libraries.copybook,
        PUBLICLOAD: libraries.publicLoad,
        DB2LOAD2: libraries.db2Load2,
        DB2SSID: settings.db2.subsystem,
        DB2PLAN: settings.db2.plan
    ]
}


def renderJcl(
    String templateName,
    String outputName,
    String programName,
    Map values
) {

    def jcl = readFile(file: "src/jcl/${templateName}")
        .replace('&PGMNAME', programName)

    values.each { key, value ->
        jcl = jcl.replace("@${key}@", value.toString())
    }

    if (jcl =~ /@[A-Z0-9_]+@/) {
        error(
            "Unresolved JCL configuration tokens " +
            "found in ${templateName}"
        )
    }

    def outputPath = "src/jcl/${outputName}"

    writeFile(
        file: outputPath,
        text: jcl
    )

    return outputPath
}


def getChangedCobolFiles() {

    def changedPrograms = env.CHANGED_PROGRAMS?.trim()

    if (!changedPrograms) {
        return []
    }

    return changedPrograms.split(',').collect { programPath ->
        [
            name: programPath.tokenize('/').last(),
            path: programPath
        ]
    }
}


pipeline {

    agent any

    options {
        disableConcurrentBuilds()
        skipDefaultCheckout()
    }

    parameters {
        string(
            name: 'MAINFRAME_ENVIRONMENT',
            defaultValue: '',
            description:
                'Environment key from mainframe-environments.json. ' +
                'Leave blank to use activeEnvironment.'
        )
    }

    environment {
        COBOL_DIR = 'src/coboldb2'
    }

    stages {

        stage('Checkout') {
            steps {
                checkout scm
            }
        }


        stage('Detect Changed Programs') {
            steps {
                script {

                    def changedFiles = bat(
                        script:
                            '@git diff --name-only --diff-filter=AM HEAD~1 HEAD',
                        returnStdout: true
                    ).trim()

                    def programs = changedFiles
                        .readLines()
                        .findAll {
                            it.startsWith('src/coboldb2/') &&
                            it.toLowerCase().endsWith('.cbl')
                        }

                    env.CHANGED_PROGRAMS = programs.join(',')

                    if (programs) {
                        echo(
                            "Changed COBOL programs: " +
                            "${programs.join(', ')}"
                        )
                    } else {
                        echo 'No COBOL programs changed.'
                    }
                }
            }
        }


        stage('Upload COBOL Sources') {

            when {
                expression {
                    return env.CHANGED_PROGRAMS?.trim()
                }
            }

            steps {

                withCredentials([
                    usernamePassword(
                        credentialsId: 'zosmf-credentials',
                        usernameVariable: 'ZOSMF_USER',
                        passwordVariable: 'ZOSMF_PASS'
                    )
                ]) {

                    script {

                        def selectedEnvironment =
                            loadEnvironmentConfiguration(
                                params.MAINFRAME_ENVIRONMENT
                            )

                        def zosmf =
                            selectedEnvironment.settings.zosmf

                        def sourcePds =
                            selectedEnvironment.settings.libraries.jenkinsSource

                        def cobolFiles = getChangedCobolFiles()

                        cobolFiles.each { file ->

                            def pgmName = file.name
                                .replaceAll(/(?i)\.cbl$/, '')
                                .toUpperCase()

                            if (!(pgmName ==~ /[A-Z0-9@#$]{1,8}/)) {
                                error(
                                    "Invalid PDS member name: ${pgmName}"
                                )
                            }

                            echo(
                                "Uploading ${file.name} to " +
                                "${sourcePds}(${pgmName})"
                            )

                            bat """
                                @echo off
                                zowe files upload file-to-data-set "${file.path}" "${sourcePds}(${pgmName})" ^
                                    --host "${zosmf.host}" ^
                                    --port "${zosmf.port}" ^
                                    --user %ZOSMF_USER% ^
                                    --password %ZOSMF_PASS% ^
                                    --reject-unauthorized false
                            """
                        }
                    }
                }
            }
        }


        stage('Compile Programs') {

            when {
                expression {
                    return env.CHANGED_PROGRAMS?.trim()
                }
            }

            steps {

                withCredentials([
                    usernamePassword(
                        credentialsId: 'zosmf-credentials',
                        usernameVariable: 'ZOSMF_USER',
                        passwordVariable: 'ZOSMF_PASS'
                    )
                ]) {

                    script {

                        def selectedEnvironment =
                            loadEnvironmentConfiguration(
                                params.MAINFRAME_ENVIRONMENT
                            )

                        def settings = selectedEnvironment.settings
                        def zosmf = settings.zosmf
                        def replacements = jclConfigurationValues(settings)

                        def cobolFiles = getChangedCobolFiles()

                        cobolFiles.each { file ->

                            def pgmName = file.name
                                .replaceAll(/(?i)\.cbl$/, '')
                                .toUpperCase()

                            def jobId = 'UNKNOWN'
                            def returnCode = 'UNKNOWN'
                            def status = 'FAILED'

                            def jclPath = ''

                            def logDirectory =
                                "build-logs/${pgmName}"

                            try {

                                echo "Compiling program: ${pgmName}"

                                jclPath = renderJcl(
                                    'COMPDB2.jcl',
                                    "COMPDB2_${pgmName}.jcl",
                                    pgmName,
                                    replacements
                                )

                                def jobOutput = bat(
                                    script: """
                                        @echo off
                                        zowe zos-jobs submit local-file "${jclPath}" ^
                                            --host "${zosmf.host}" ^
                                            --port "${zosmf.port}" ^
                                            --user %ZOSMF_USER% ^
                                            --password %ZOSMF_PASS% ^
                                            --reject-unauthorized false ^
                                            --wait-for-output ^
                                            --response-format-json
                                    """,
                                    returnStdout: true
                                ).trim()

                                def jobResult = readJSON(
                                    text: jobOutput,
                                    returnPojo: true
                                )

                                def jobData =
                                    jobResult.data ?: jobResult

                                jobId =
                                    jobData.jobid?.toString() ?: 'UNKNOWN'

                                returnCode =
                                    jobData.retcode?.toString() ?: 'UNKNOWN'

                                echo "Program     : ${pgmName}"
                                echo "Job ID      : ${jobId}"
                                echo "Return Code : ${returnCode}"

                                if (!(jobId ==~ /[A-Z]+\d+/)) {
                                    error(
                                        "Invalid or missing JES Job ID " +
                                        "for ${pgmName}: ${jobId}"
                                    )
                                }

                                // Download the complete JES spool output.
                                echo "Downloading JES logs for ${jobId}"

                                def downloadStatus = bat(
                                    returnStatus: true,
                                    script: """
                                        @echo off
                                        zowe zos-jobs download output "${jobId}" ^
                                            --directory "${logDirectory}" ^
                                            --host "${zosmf.host}" ^
                                            --port "${zosmf.port}" ^
                                            --user %ZOSMF_USER% ^
                                            --password %ZOSMF_PASS% ^
                                            --reject-unauthorized false
                                    """
                                )

                                if (downloadStatus != 0) {
                                    error(
                                        "JES spool download failed for " +
                                        "${pgmName}, Job ID: ${jobId}"
                                    )
                                }

                                // Validate the actual JES return code.
                                def rcMatch =
                                    (returnCode =~ /^CC\s+(\d+)$/)

                                if (!rcMatch.matches()) {
                                    error(
                                        "Unexpected JES return code: " +
                                        "${returnCode}"
                                    )
                                }

                                def rc = rcMatch.group(1).toInteger()

                                if (rc == 0) {
                                    status = 'SUCCESS'
                                } else if (rc == 4) {
                                    status = 'WARNING'
                                } else {
                                    status = 'FAILED'
                                }

                                echo '----------------------------------------'
                                echo "Program     : ${pgmName}"
                                echo "Job ID      : ${jobId}"
                                echo "Return Code : ${returnCode}"
                                echo "Status      : ${status}"
                                echo '----------------------------------------'

                                if (status == 'FAILED') {
                                    error(
                                        "Compilation FAILED: ${pgmName}, " +
                                        "Job ID: ${jobId}, " +
                                        "Return Code: ${returnCode}"
                                    )
                                }

                            } finally {

                                compilationResults.add([
                                    program: pgmName,
                                    jobId: jobId,
                                    returnCode: returnCode,
                                    status: status
                                ])

                                if (jclPath && fileExists(jclPath)) {
                                    bat(
                                        returnStatus: true,
                                        script:
                                            "del /F /Q \"${jclPath.replace('/', '\\')}\""
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }


        stage('Bind Programs') {

            when {
                expression {
                    return false
                }
            }

            steps {
                echo(
                    'Bind stage disabled for automatic Git builds.'
                )
            }
        }


        stage('Run Programs') {

            when {
                expression {
                    return false
                }
            }

            steps {
                echo(
                    'Run stage disabled for automatic Git builds.'
                )
            }
        }
    }


    post {

        always {

            script {

                def summary = ''

                summary += 'MAINFRAME COMPILATION SUMMARY\n'
                summary += '========================================\n'
                summary += "Jenkins Job   : ${env.JOB_NAME}\n"
                summary += "Jenkins Build : ${env.BUILD_NUMBER}\n"
                summary += '========================================\n\n'

                if (compilationResults.isEmpty()) {

                    summary += 'No compilation results recorded.\n'

                } else {

                    compilationResults.each { result ->

                        summary += "Program     : ${result.program}\n"
                        summary += "Job ID      : ${result.jobId}\n"
                        summary += "Return Code : ${result.returnCode}\n"
                        summary += "Status      : ${result.status}\n"
                        summary += '----------------------------------------\n'
                    }
                }

                echo summary

                writeFile(
                    file: 'compilation-summary.txt',
                    text: summary
                )

                archiveArtifacts(
                    artifacts:
                        'build-logs/**/*.txt,compilation-summary.txt',
                    allowEmptyArchive: false
                )
            }
        }

        success {
            echo 'Jenkins compilation pipeline completed successfully.'
        }

        failure {
            echo 'Pipeline failed. Review the archived JES logs.'
        }
    }
}