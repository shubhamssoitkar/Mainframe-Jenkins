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

    // Check for unresolved configuration placeholders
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

pipeline {

    agent any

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
        COBOL_DIR = "src/coboldb2"
    }

    stages {

        stage('Checkout') {
            steps {
                checkout scm
            }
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
                    script: '@git diff --name-only --diff-filter=AM HEAD~1 HEAD',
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
                    echo "Changed COBOL programs: ${programs.join(', ')}"
                } else {
                    echo "No COBOL programs changed."
                }
            }
        }
    }

    stage('Upload COBOL Sources') {
        // Keep your existing code here
    }

    stage('Compile Programs') {
        // Keep your existing code here
    }
}

        stage('Upload COBOL Sources') {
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

                        def cobolFiles =
                            findFiles(glob: "${COBOL_DIR}/*.cbl")

                        cobolFiles.each { file ->

                            def pgmName = file.name
                                .replaceAll(/(?i)\.cbl$/, "")
                                .toUpperCase()

                            echo "Uploading ${file.name} to ${sourcePds}(${pgmName})"

                            bat """
                                zowe files upload file-to-data-set "${file.path}" "${sourcePds}(${pgmName})" ^
                                    --host "${zosmf.host}" --port "${zosmf.port}" ^
                                    --user %ZOSMF_USER% --password %ZOSMF_PASS% ^
                                    --reject-unauthorized false
                            """
                        }
                    }
                }
            }
        }

        stage('Compile Programs') {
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

                        def cobolFiles =
                            findFiles(glob: "${COBOL_DIR}/*.cbl")

                        cobolFiles.each { file ->

                            def pgmName = file.name
                                .replaceAll(/(?i)\.cbl$/, "")
                                .toUpperCase()

                            echo "Submitting compile JCL for ${pgmName}"

                            def jclPath = renderJcl(
                                "COMPDB2.jcl",
                                "COMPDB2_${pgmName}.jcl",
                                pgmName,
                                replacements
                            )

                            try {

                                bat """
                                    zowe zos-jobs submit local-file "${jclPath}" ^
                                        --host "${zosmf.host}" --port "${zosmf.port}" ^
                                        --user %ZOSMF_USER% --password %ZOSMF_PASS% ^
                                        --reject-unauthorized false --view-all-spool-content
                                """

                            } finally {

                                bat(
                                    returnStatus: true,
                                    script: "del /Q \"${jclPath}\""
                                )
                            }
                        }
                    }
                }
            }
        }

        stage('Bind Programs') {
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

                        def cobolFiles =
                            findFiles(glob: "${COBOL_DIR}/*.cbl")

                        cobolFiles.each { file ->

                            def pgmName = file.name
                                .replaceAll(/(?i)\.cbl$/, "")
                                .toUpperCase()

                            echo "Submitting bind JCL for ${pgmName}"

                            def jclPath = renderJcl(
                                "BINDDB2.jcl",
                                "BINDDB2_${pgmName}.jcl",
                                pgmName,
                                replacements
                            )

                            try {

                                bat """
                                    zowe zos-jobs submit local-file "${jclPath}" ^
                                        --host "${zosmf.host}" --port "${zosmf.port}" ^
                                        --user %ZOSMF_USER% --password %ZOSMF_PASS% ^
                                        --reject-unauthorized false --view-all-spool-content
                                """

                            } finally {

                                bat(
                                    returnStatus: true,
                                    script: "del /Q \"${jclPath}\""
                                )
                            }
                        }
                    }
                }
            }
        }

        stage('Run Programs') {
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

                        def cobolFiles =
                            findFiles(glob: "${COBOL_DIR}/*.cbl")

                        cobolFiles.each { file ->

                            def pgmName = file.name
                                .replaceAll(/(?i)\.cbl$/, "")
                                .toUpperCase()

                            echo "Submitting run JCL for ${pgmName}"

                            def jclPath = renderJcl(
                                "RUNJCL.jcl",
                                "RUNJCL_${pgmName}.jcl",
                                pgmName,
                                replacements
                            )

                            try {

                                bat """
                                    zowe zos-jobs submit local-file "${jclPath}" ^
                                        --host "${zosmf.host}" --port "${zosmf.port}" ^
                                        --user %ZOSMF_USER% --password %ZOSMF_PASS% ^
                                        --reject-unauthorized false --view-all-spool-content
                                """

                            } finally {

                                bat(
                                    returnStatus: true,
                                    script: "del /Q \"${jclPath}\""
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    post {
        failure {
            echo "Pipeline failed. Check Jenkins console output."
        }
    }
}