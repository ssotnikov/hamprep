#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Direct,
    [Parameter(Mandatory)] [string] $RuStore,
    [string] $SdkRoot = $env:ANDROID_HOME
)

$ErrorActionPreference = 'Stop'
if (-not $SdkRoot) { $SdkRoot = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
$tools = Join-Path $SdkRoot 'build-tools\36.0.0'
$manifest = [xml] (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'AndroidManifest.xml'))
$expectedPackage = $manifest.DocumentElement.GetAttribute('package')
$androidNs = 'http://schemas.android.com/apk/res/android'
$expectedName = $manifest.DocumentElement.GetAttribute('versionName', $androidNs)
$expectedCode = $manifest.DocumentElement.GetAttribute('versionCode', $androidNs)
$expectedMin = $manifest.SelectSingleNode('/manifest/uses-sdk').GetAttribute('minSdkVersion', $androidNs)
$expectedTarget = $manifest.SelectSingleNode('/manifest/uses-sdk').GetAttribute('targetSdkVersion', $androidNs)

function Read-VerifiedApk([string] $Path, [bool] $Store) {
    $resolved = (Resolve-Path -LiteralPath $Path).Path
    $badging = & "$tools\aapt2.exe" dump badging $resolved
    $expected = "package: name='$expectedPackage' versionCode='$expectedCode' versionName='$expectedName'"
    if ($LASTEXITCODE -ne 0 -or -not ($badging | Where-Object { $_.StartsWith($expected) }) -or
        ($badging -notcontains "minSdkVersion:'$expectedMin'" -and $badging -notcontains "sdkVersion:'$expectedMin'") -or
        $badging -notcontains "targetSdkVersion:'$expectedTarget'") {
        throw "Unexpected package, version or SDK levels in $resolved"
    }

    # The store build adds only the AndroidX private receiver permission.
    $expectedPermissions = @($manifest.SelectNodes('/manifest/uses-permission') |
        ForEach-Object { $_.GetAttribute('name', $androidNs) })
    if ($Store) { $expectedPermissions += "$expectedPackage.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION" }
    $actualPermissions = @($badging | Select-String "^uses-permission[^:]*: name='([^']+)'" |
        ForEach-Object { $_.Matches[0].Groups[1].Value })
    $differences = Compare-Object $expectedPermissions $actualPermissions -CaseSensitive
    if ($differences) {
        throw "Unexpected or missing APK permissions in ${resolved}: $($differences.InputObject -join ', ')"
    }

    $signature = & "$tools\apksigner.bat" verify --print-certs $resolved
    if ($LASTEXITCODE -ne 0) { throw "APK signature verification failed: $resolved" }
    $certificates = @($signature | Select-String '^Signer #\d+ certificate SHA-256 digest: (\w+)$' |
        ForEach-Object { $_.Matches[0].Groups[1].Value } | Sort-Object)
    if (-not $certificates.Count) { throw "Missing signer certificate in $resolved" }

    $manifestTree = & "$tools\aapt2.exe" dump xmltree $resolved --file AndroidManifest.xml
    $sdkManifest = [bool] ($manifestTree | Select-String 'RuStoreApplication|ru\.rustore\.sdk|RemoteAppUpdateFlowProvider')
    if ($LASTEXITCODE -ne 0 -or $sdkManifest -ne $Store) { throw "Unexpected RuStore manifest entries in $resolved" }

    $archive = [IO.Compression.ZipFile]::OpenRead($resolved)
    try {
        $assets = @{}
        foreach ($name in 'hamprep.html', 'handbook.js') {
            $entry = $archive.GetEntry("assets/$name")
            if (-not $entry) { throw "Missing $name in $resolved" }
            $stream = $entry.Open()
            try { $assets[$name] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)) }
            finally { $stream.Dispose() }
        }
        $storeAsset = $null -ne $archive.GetEntry('assets/rustore-update.js')
        $sdkDex = $false
        foreach ($entry in $archive.Entries | Where-Object { $_.FullName -match '^classes\d*\.dex$' }) {
            $stream = $entry.Open()
            $data = [IO.MemoryStream]::new()
            try {
                $stream.CopyTo($data)
                $descriptor = [Text.Encoding]::ASCII.GetString($data.GetBuffer(), 0, [int] $data.Length)
                if ($descriptor.Contains('Lru/rustore/sdk/appupdate/manager/RuStoreAppUpdateManager;')) {
                    $sdkDex = $true
                    break
                }
            } finally { $data.Dispose(); $stream.Dispose() }
        }
        if ($storeAsset -ne $Store -or $sdkDex -ne $Store) { throw "Unexpected RuStore code or assets in $resolved" }
    } finally { $archive.Dispose() }

    [pscustomobject] @{
        Certificate = $certificates -join ','
        Assets = $assets
        Hash = (Get-FileHash -LiteralPath $resolved -Algorithm SHA256).Hash.ToLowerInvariant()
    }
}

$directInfo = Read-VerifiedApk $Direct $false
$storeInfo = Read-VerifiedApk $RuStore $true
if ($directInfo.Certificate -ne $storeInfo.Certificate) { throw 'APK signing certificates differ' }
foreach ($name in 'hamprep.html', 'handbook.js') {
    if ($directInfo.Assets[$name] -ne $storeInfo.Assets[$name]) { throw "Bundled $name differs between APKs" }
}
"$($directInfo.Hash)  hamprepru.apk"
"$($storeInfo.Hash)  hamprepru-rustore.apk"
