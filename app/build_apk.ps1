param(
    [switch]$Clean,
    [switch]$Install,
    [switch]$KeepOld
)

$ErrorActionPreference = "Stop"

$AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Split-Path -Parent $AppDir
$PubspecPath = Join-Path $AppDir "pubspec.yaml"

# Parse version from pubspec.yaml (e.g. "version: 1.4.1+6" -> "1.4.1")
$VersionLine = Select-String -Path $PubspecPath -Pattern '^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)' | Select-Object -First 1
if (-not $VersionLine) {
    throw "Failed to parse version from $PubspecPath"
}
$Version = $VersionLine.Matches[0].Groups[1].Value
$ApkFileName = "phantom-chat-v$Version.apk"

# Configure local Flutter / Android SDK environment
$env:PATH = "D:\flutter\bin;D:\Git\cmd;C:\Program Files\Android\Android Studio\jbr\bin;D:\Android\Sdk\platform-tools;$env:PATH"
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
$env:ANDROID_HOME = "D:\Android\Sdk"
$env:ANDROID_SDK_ROOT = "D:\Android\Sdk"
$env:GRADLE_USER_HOME = "D:\Android\.gradle"
$env:PUB_HOSTED_URL = "https://pub.flutter-io.cn"
$env:FLUTTER_STORAGE_BASE_URL = "https://storage.flutter-io.cn"

Push-Location $AppDir
try {
    if ($Clean) {
        Write-Host "[1/3] Running flutter clean & pub get..." -ForegroundColor Cyan
        flutter clean
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        flutter pub get
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }

    Write-Host "[2/3] Building Release APK (v$Version)..." -ForegroundColor Cyan
    flutter build apk --release --suppress-analytics
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    $BuiltApk = Join-Path $AppDir "build\app\outputs\flutter-apk\app-release.apk"
    if (-not (Test-Path $BuiltApk)) {
        throw "Built APK not found at $BuiltApk"
    }

    $RootApkPath = Join-Path $RepoRoot $ApkFileName
    $ReleasesDir = Join-Path $RepoRoot "backend\data\releases"
    $ReleaseApkPath = Join-Path $ReleasesDir $ApkFileName
    New-Item -ItemType Directory -Force -Path $ReleasesDir | Out-Null

    if (-not $KeepOld) {
        Get-ChildItem -Path $RepoRoot -Filter "phantom-chat-v*.apk" -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -ne $RootApkPath } |
            Remove-Item -Force -ErrorAction SilentlyContinue
        Get-ChildItem -Path $ReleasesDir -Filter "phantom-chat-v*.apk" -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -ne $ReleaseApkPath } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }

    Copy-Item $BuiltApk $RootApkPath -Force
    Copy-Item $BuiltApk $ReleaseApkPath -Force

    $SizeMb = [Math]::Round((Get-Item $RootApkPath).Length / 1MB, 2)
    Write-Host "[3/3] Output ready: $RootApkPath ($SizeMb MB)" -ForegroundColor Green
    Write-Host "      Local Web download synced: $ReleaseApkPath" -ForegroundColor Green

    if ($Install) {
        Write-Host "[ADB] Installing $ApkFileName..." -ForegroundColor Cyan
        & "D:\Android\Sdk\platform-tools\adb.exe" install -r -d $RootApkPath
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }
} finally {
    Pop-Location
}
