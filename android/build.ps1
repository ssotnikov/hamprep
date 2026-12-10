#Requires -Version 7.2
[CmdletBinding()]
param(
    [string] $SdkRoot = $env:ANDROID_HOME,
    [string] $JdkRoot = $env:JAVA_HOME,
    [string] $Output,
    [string] $PairDirectory,
    [string] $Gradle = 'gradle.bat',
    [switch] $DebugWebView,
    [switch] $SkipTelegram
)

$ErrorActionPreference = 'Stop'

$manifestText = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'AndroidManifest.xml'))
$manifestXml = [xml] $manifestText
$version = $manifestXml.DocumentElement.GetAttribute('versionName', 'http://schemas.android.com/apk/res/android')
$versionCode = $manifestXml.DocumentElement.GetAttribute('versionCode', 'http://schemas.android.com/apk/res/android')
$pair = $PSBoundParameters.ContainsKey('PairDirectory')
if ($pair -and ($Output -or $DebugWebView -or -not $PairDirectory)) {
    throw 'PairDirectory requires a new output directory and cannot be combined with Output or DebugWebView'
}
if ($version -cnotmatch '^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.+-]+)?$' -or
    $version.EndsWith('.') -or $versionCode -notmatch '^[1-9]\d*$') {
    throw 'Invalid Android version in AndroidManifest.xml'
}
$standardRelease = -not $Output -and -not $DebugWebView -and -not $pair
if ($pair) {
    $PairDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PairDirectory)
    if (Test-Path -LiteralPath $PairDirectory) { throw 'PairDirectory already exists' }
    $Output = Join-Path $PairDirectory 'hamprepru.apk'
}
if (-not $Output) {
    if (-not $version -or $version.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
        $version.TrimEnd(' ', '.') -ne $version) {
        throw 'Android versionName must be a valid release directory name'
    }
    $apkName = if ($DebugWebView) { 'hamprepru-debug.apk' } else { 'hamprepru.apk' }
    $releaseDirectory = Join-Path (Join-Path $PSScriptRoot 'releases') $version
    $Output = Join-Path $releaseDirectory $apkName
}
$destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
$handbookName = 'hamprep.html'
if ($standardRelease) {
    $desktopDestination = Join-Path ([IO.Path]::GetDirectoryName($destination)) $handbookName
    if ((Test-Path -LiteralPath $destination) -or (Test-Path -LiteralPath $desktopDestination)) {
        throw 'Standard release artifacts already exist for this version'
    }
}
$telegramDirectory = Join-Path $env:LOCALAPPDATA 'RadioExam\Telegram'
$sendToTelegram = $standardRelease -and -not $SkipTelegram -and
    (Test-Path -LiteralPath (Join-Path $telegramDirectory 'delivery.json') -PathType Leaf)
$telegramHash = $null

function Invoke-BuildTool {
    param([string] $Tool, [string[]] $Arguments)
    & $Tool @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$([IO.Path]::GetFileName($Tool)) failed with exit code $LASTEXITCODE"
    }
}

if (-not $SdkRoot) { $SdkRoot = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
if (-not $JdkRoot) {
    $JdkRoot = Split-Path -Parent (Split-Path -Parent (Get-Command javac.exe).Source)
}
$tools = Join-Path $SdkRoot 'build-tools\36.0.0'
$compileSdk = 36
$platform = Join-Path $SdkRoot 'platforms\android-36\android.jar'
if (-not (Test-Path -LiteralPath $platform)) {
    $platform = Join-Path $SdkRoot 'platforms\android-37.0\android.jar'
    $compileSdk = 37
}
foreach ($required in @($platform, "$tools\aapt2.exe", "$JdkRoot\bin\javac.exe")) {
    if (-not (Test-Path -LiteralPath $required)) { throw "Missing build dependency: $required" }
}

$work = [IO.Directory]::CreateTempSubdirectory('hamprepru-').FullName
$previousJavaHome = $env:JAVA_HOME
$previousAndroidHome = $env:ANDROID_HOME
$previousSigningPassword = $env:HAM_EXAM_SIGNING_PASSWORD
$pairStaging = $null
try {
    $env:JAVA_HOME = $JdkRoot
    $env:ANDROID_HOME = $SdkRoot
    $generated = [IO.Directory]::CreateDirectory((Join-Path $work 'generated')).FullName
    $assets = [IO.Directory]::CreateDirectory((Join-Path $work 'assets')).FullName
    $classes = [IO.Directory]::CreateDirectory((Join-Path $work 'classes')).FullName
    $dex = [IO.Directory]::CreateDirectory((Join-Path $work 'dex')).FullName
    $inputScript = Join-Path $work 'input.js'
    $handbookArguments = @((Join-Path $PSScriptRoot 'prepare-handbook.mjs'),
        (Join-Path $PSScriptRoot "..\html\$handbookName"), $assets, $inputScript, $version)
    if ($standardRelease) {
        $desktopSource = Join-Path $work $handbookName
        $handbookArguments += $desktopSource
    }
    Invoke-BuildTool node.exe $handbookArguments
    Invoke-BuildTool npm.cmd @('exec', '--yes', '--package=esbuild@0.25.12', '--', 'esbuild',
        $inputScript, '--target=chrome69', "--outfile=$assets\handbook.js", '--log-level=warning')

    # The Windows SDK tools can fail on non-ASCII project paths.
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'res'), (Join-Path $PSScriptRoot 'src') -Destination $work -Recurse
    $manifest = Join-Path $work 'AndroidManifest.xml'
    if ($DebugWebView) {
        $manifestText = $manifestText.Replace('<application', '<application android:debuggable="true"')
    }
    [IO.File]::WriteAllText($manifest, $manifestText)
    $resources = Join-Path $work 'resources.zip'
    $unsigned = Join-Path $work 'unsigned.apk'
    $aligned = Join-Path $work 'aligned.apk'
    $signed = Join-Path $work 'signed.apk'
    Invoke-BuildTool "$tools\aapt2.exe" @('compile', '--dir', (Join-Path $work 'res'), '-o', $resources)
    Invoke-BuildTool "$tools\aapt2.exe" @('link', '-I', $platform, '--manifest', $manifest,
        '-A', $assets, '--java', $generated, '-o', $unsigned, $resources)

    $sources = Get-ChildItem -LiteralPath (Join-Path $work 'src'), $generated -Recurse -Filter '*.java' -File
    Invoke-BuildTool "$JdkRoot\bin\javac.exe" (@('--release', '8', '-encoding', 'UTF-8',
        '-classpath', $platform, '-d', $classes) + $sources.FullName)
    $classJar = Join-Path $work 'classes.jar'
    Invoke-BuildTool "$JdkRoot\bin\jar.exe" @('--create', '--file', $classJar, '-C', $classes, '.')
    Invoke-BuildTool "$tools\d8.bat" @('--min-api', '26', '--lib', $platform, '--output', $dex, $classJar)
    Invoke-BuildTool "$JdkRoot\bin\jar.exe" @('--update', '--file', $unsigned, '-C', $dex, 'classes.dex')
    Invoke-BuildTool "$tools\zipalign.exe" @('-f', '4', $unsigned, $aligned)

    $keyDirectory = [IO.Directory]::CreateDirectory((Join-Path $env:USERPROFILE '.android\hamprepru')).FullName
    $keyStore = Join-Path $keyDirectory 'signing.p12'
    $passwordFile = Join-Path $keyDirectory 'signing-password.dpapi'
    if ($pair -and (-not (Test-Path -LiteralPath $keyStore) -or -not (Test-Path -LiteralPath $passwordFile))) {
        throw 'A release pair requires the existing Android release signing key and password'
    }
    if (-not (Test-Path -LiteralPath $passwordFile)) {
        if (Test-Path -LiteralPath $keyStore) { throw "Missing password for $keyStore" }
        $secret = [Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(24))
        ConvertTo-SecureString $secret -AsPlainText -Force | ConvertFrom-SecureString |
            Set-Content -LiteralPath $passwordFile
    }
    $securePassword = Get-Content -LiteralPath $passwordFile | ConvertTo-SecureString
    $env:HAM_EXAM_SIGNING_PASSWORD = [Net.NetworkCredential]::new('', $securePassword).Password
    if (-not (Test-Path -LiteralPath $keyStore)) {
        Invoke-BuildTool "$JdkRoot\bin\keytool.exe" @('-genkeypair', '-keystore', $keyStore,
            '-storetype', 'PKCS12', '-storepass:env', 'HAM_EXAM_SIGNING_PASSWORD', '-alias', 'hamprepru',
            '-keyalg', 'RSA', '-keysize', '2048', '-validity', '10000', '-dname', 'CN=Ham Exam')
    }
    Invoke-BuildTool "$tools\apksigner.bat" @('sign', '--ks', $keyStore,
        '--ks-pass', 'env:HAM_EXAM_SIGNING_PASSWORD', '--ks-key-alias', 'hamprepru',
        '--v4-signing-enabled', 'false', '--out', $signed, $aligned)
    Invoke-BuildTool "$tools\apksigner.bat" @('verify', $signed)
    if ($pair) {
        $storeProject = Join-Path $work 'rustore'
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'store-build') -Destination $storeProject -Recurse
        $gradleFiles = 'build.gradle', 'settings.gradle' | ForEach-Object { Join-Path $storeProject $_ }
        Move-Item -LiteralPath $gradleFiles -Destination $work
        $env:HAM_EXAM_SIGNING_PASSWORD = $null
        try {
            Invoke-BuildTool $Gradle @('--no-daemon', '-p', $work, ":assembleRelease", "-PhandbookCompileSdk=$compileSdk")
        } finally {
            $env:HAM_EXAM_SIGNING_PASSWORD = [Net.NetworkCredential]::new('', $securePassword).Password
        }
        $storeUnsigned = Join-Path $work 'build\outputs\apk\release\hamprepru-rustore-release-unsigned.apk'
        $storeSigned = Join-Path $work 'rustore-signed.apk'
        Invoke-BuildTool "$tools\apksigner.bat" @('sign', '--ks', $keyStore,
            '--ks-pass', 'env:HAM_EXAM_SIGNING_PASSWORD', '--ks-key-alias', 'hamprepru',
            '--v4-signing-enabled', 'false', '--out', $storeSigned, $storeUnsigned)
        $hashes = & (Join-Path $PSScriptRoot 'verify-apk-pair.ps1') -SdkRoot $SdkRoot -Direct $signed -RuStore $storeSigned
        $pairParent = [IO.Path]::GetDirectoryName($PairDirectory)
        [IO.Directory]::CreateDirectory($pairParent) | Out-Null
        $pairStaging = Join-Path $pairParent ('.hamprepru-pair-' + [Guid]::NewGuid().ToString('N'))
        [IO.Directory]::CreateDirectory($pairStaging) | Out-Null
        [IO.File]::Copy($signed, (Join-Path $pairStaging 'hamprepru.apk'))
        [IO.File]::Copy($storeSigned, (Join-Path $pairStaging 'hamprepru-rustore.apk'))
        [IO.File]::WriteAllLines((Join-Path $pairStaging 'SHA256SUMS'), [string[]] $hashes)
        [IO.Directory]::Move($pairStaging, $PairDirectory)
        Get-Item -LiteralPath $destination, (Join-Path $PairDirectory 'hamprepru-rustore.apk')
        return
    }
    if ($sendToTelegram) {
        $telegramHash = (Get-FileHash -LiteralPath $signed -Algorithm SHA256).Hash
    }
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination)) | Out-Null
    if ($standardRelease) {
        # Stage both files on the destination volume before exposing the release APK.
        $stagingId = [Guid]::NewGuid().ToString('N')
        $stagedApk = "$destination.$stagingId.tmp"
        $stagedDesktop = "$desktopDestination.$stagingId.tmp"
        $desktopInstalled = $false
        try {
            [IO.File]::Copy($signed, $stagedApk)
            [IO.File]::Copy($desktopSource, $stagedDesktop)
            if (Test-Path -LiteralPath $destination) { throw 'Release APK already exists' }
            [IO.File]::Move($stagedDesktop, $desktopDestination)
            $desktopInstalled = $true
            [IO.File]::Move($stagedApk, $destination)
        } catch {
            if ($desktopInstalled) { [IO.File]::Delete($desktopDestination) }
            throw
        } finally {
            [IO.File]::Delete($stagedApk)
            [IO.File]::Delete($stagedDesktop)
        }
    } else {
        [IO.File]::Copy($signed, $destination, $true)
    }
    Get-Item -LiteralPath $destination
} finally {
    $env:JAVA_HOME = $previousJavaHome
    $env:ANDROID_HOME = $previousAndroidHome
    $env:HAM_EXAM_SIGNING_PASSWORD = $previousSigningPassword
    if ($pairStaging -and [IO.Directory]::Exists($pairStaging)) {
        foreach ($file in 'hamprepru.apk', 'hamprepru-rustore.apk', 'SHA256SUMS') {
            [IO.File]::Delete((Join-Path $pairStaging $file))
        }
        [IO.Directory]::Delete($pairStaging)
    }
    $tempRoot = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path
    $resolvedWork = (Resolve-Path -LiteralPath $work).Path
    if ([IO.Path]::GetDirectoryName($resolvedWork) -eq $tempRoot.TrimEnd('\') -and
        [IO.Path]::GetFileName($resolvedWork).StartsWith('hamprepru-')) {
        [IO.Directory]::Delete($resolvedWork, $true)
    }
}

if ($standardRelease) {
    try {
        & (Join-Path $PSScriptRoot 'publish-handbook.ps1') -Path $desktopDestination -VersionCode $versionCode
    } catch {
        throw "Release files were created, but desktop publication failed. Retry publish-handbook.ps1 with versionCode $versionCode and '$desktopDestination'. $($_.Exception.Message)"
    }
}

if ($sendToTelegram) {
    $telegramPython = Join-Path $telegramDirectory 'venv\Scripts\python.exe'
    $telegramScript = Join-Path $env:USERPROFILE '.codex\skills\telegram-apk-delivery\scripts\send_apk.py'
    $env:HAM_EXAM_SIGNING_PASSWORD = $null
    try {
        & $telegramPython -I $telegramScript send $destination --sha256 $telegramHash | Out-Host
        if ($LASTEXITCODE -ne 0) {
            Write-Warning 'APK built locally. Telegram delivery did not complete.'
        }
    } catch {
        Write-Warning 'APK built locally. Telegram delivery could not run. Check the local Telegram setup.'
    } finally {
        $env:HAM_EXAM_SIGNING_PASSWORD = $previousSigningPassword
    }
}
