# One-click Android project initializer for Week 1 Spike
# Run this inside D:\King's Game\app after installing Flutter SDK + Android SDK.

$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    Write-Error "未检测到 flutter 命令。请先安装 Flutter SDK 并将其 bin 目录加入 PATH。"
    exit 1
}

Write-Host "[1/4] Generating Android Gradle wrapper & platform files..." -ForegroundColor Cyan
flutter create . --platforms=android --org com.kingsgame --project-name kings_game_app

Write-Host "[2/4] Applying Android 13/14+ AndroidManifest.xml (ForegroundService + GPS + Notifications)..." -ForegroundColor Cyan
Copy-Item -Force ".\android_templates\AndroidManifest.xml" ".\android\app\src\main\AndroidManifest.xml"

Write-Host "[3/4] Patching Android Gradle config (SDK 24~34 + Core Library Desugaring)..." -ForegroundColor Cyan
$ktsPath = ".\android\app\build.gradle.kts"
$groovyPath = ".\android\app\build.gradle"

if (Test-Path $ktsPath) {
    $content = Get-Content -Raw $ktsPath
    $content = $content -replace "minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = 24"
    $content = $content -replace "compileSdk\s*=\s*flutter\.compileSdkVersion", "compileSdk = 36"
    $content = $content -replace "targetSdk\s*=\s*flutter\.targetSdkVersion", "targetSdk = 35"

    if ($content -notmatch "isCoreLibraryDesugaringEnabled") {
        $content = $content -replace "(compileOptions\s*\{)", "`$1`n        isCoreLibraryDesugaringEnabled = true"
    }
    if ($content -notmatch "desugar_jdk_libs") {
        $content = $content.TrimEnd() + "`n`ndependencies {`n    coreLibraryDesugaring(`"com.android.tools:desugar_jdk_libs:2.1.4`")`n}`n"
    }
    Set-Content -Path $ktsPath -Value $content -Encoding UTF8
    Write-Host "Updated $ktsPath" -ForegroundColor Green
} elseif (Test-Path $groovyPath) {
    $content = Get-Content -Raw $groovyPath
    $content = $content -replace "minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = 24"
    $content = $content -replace "minSdkVersion\s+flutter\.minSdkVersion", "minSdkVersion 24"
    $content = $content -replace "compileSdk\s*=\s*flutter\.compileSdkVersion", "compileSdk = 34"
    $content = $content -replace "compileSdkVersion\s+flutter\.compileSdkVersion", "compileSdkVersion 34"
    $content = $content -replace "targetSdk\s*=\s*flutter\.targetSdkVersion", "targetSdk = 34"
    $content = $content -replace "targetSdkVersion\s+flutter\.targetSdkVersion", "targetSdkVersion 34"

    if ($content -notmatch "coreLibraryDesugaringEnabled") {
        $content = $content -replace "(compileOptions\s*\{)", "`$1`n        coreLibraryDesugaringEnabled true"
    }
    if ($content -notmatch "desugar_jdk_libs") {
        $content = $content.TrimEnd() + "`n`ndependencies {`n    coreLibraryDesugaring 'com.android.tools:desugar_jdk_libs:2.1.4'`n}`n"
    }
    Set-Content -Path $groovyPath -Value $content -Encoding UTF8
    Write-Host "Updated $groovyPath" -ForegroundColor Green
}

Write-Host "[4/4] Fetching Flutter packages..." -ForegroundColor Cyan
flutter pub get

Write-Host "`nDone! Next step: run 'flutter build apk --debug' to build the Spike APK." -ForegroundColor Green
