param(
  [string]$Targets = "windows",
  [string]$Version = "",
  [switch]$SkipTests,
  [switch]$Publish,
  [switch]$Patch,
  [switch]$ForceRelease
)

$ErrorActionPreference = "Stop"
$RootDir = Split-Path -Parent $PSScriptRoot
Set-Location $RootDir

if ($Publish -and -not $ForceRelease -and (Test-Path "shorebird.yaml") -and -not ((Get-Content "shorebird.yaml" -Raw) -match "REPLACE_WITH_SHOREBIRD_APP_ID")) {
  $prevTag = (git describe --tags --abbrev=0 --match "v*" 2>$null)
  if ($prevTag) {
    $changed = @(git diff --name-only "$prevTag..HEAD")
    $hasNative = $changed | Where-Object { $_ -match '^(android/|macos/|windows/|ios/|linux/|assets/|shorebird\.yaml$|pubspec\.lock$)' }
    if ($changed.Count -gt 0 -and -not $hasNative) {
      throw "自 $prevTag 以来仅改动了 Dart 代码，请直接执行 .\scripts\release.ps1 -Patch 走三端热更新（免重装）；如确需发新底座包请加 -ForceRelease"
    }
  }
}

if ($Version -ne "") {
  if ($Version -notmatch '^\d+\.\d+\.\d+(\+\d+)?$') {
    throw "版本号格式无效: $Version"
  }
  $pubspec = Get-Content "pubspec.yaml" -Raw -Encoding UTF8
  if ($Version -notlike "*+*") {
    $m = [regex]::Match($pubspec, '(?m)^version:\s*\d+\.\d+\.\d+\+(\d+)')
    $nextBuild = if ($m.Success) { [int]$m.Groups[1].Value + 1 } else { 1 }
    $Version = "$Version+$nextBuild"
  }
  $pubspec = [regex]::Replace($pubspec, '(?m)^version:\s*.*$', "version: $Version", 1)
  Set-Content "pubspec.yaml" $pubspec -Encoding UTF8 -NoNewline
  $verNameOnly = ($Version -split '\+')[0]
  if (Test-Path "lib\core\app_version.dart") {
    $av = Get-Content "lib\core\app_version.dart" -Raw -Encoding UTF8
    $av = [regex]::Replace($av, "const String kFallbackAppVersion = '[^']+';", "const String kFallbackAppVersion = '$verNameOnly';", 1)
    Set-Content "lib\core\app_version.dart" $av -Encoding UTF8 -NoNewline
  }
  Write-Host "[release] 更新 pubspec.yaml 版本号 -> $Version"
}

$rawLine = (Get-Content "pubspec.yaml" | Select-String -Pattern '^version:' | Select-Object -First 1).Line
$rawVersion = ($rawLine -split '\s+')[1].Trim()
$versionName = ($rawVersion -split '\+')[0]
$tagName = "v$versionName"
$outDir = Join-Path $RootDir "dist\$tagName"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

Write-Host "[release] 版本: $rawVersion ($tagName)"
Write-Host "[release] 输出目录: $outDir"

if ($Patch -and $Publish) {
  throw "-Publish（整包底座）与 -Patch（热更新补丁）二选一，不可同时使用"
}

if ($Patch) {
  if ($Publish -and -not $ForceRelease -and (Test-Path "shorebird.yaml") -and -not ((Get-Content "shorebird.yaml" -Raw) -match "REPLACE_WITH_SHOREBIRD_APP_ID")) {
  $prevTag = (git describe --tags --abbrev=0 --match "v*" 2>$null)
  if ($prevTag) {
    $changed = @(git diff --name-only "$prevTag..HEAD")
    $hasNative = $changed | Where-Object { $_ -match '^(android/|macos/|windows/|ios/|linux/|assets/|shorebird\.yaml$|pubspec\.lock$)' }
    if ($changed.Count -gt 0 -and -not $hasNative) {
      throw "自 $prevTag 以来仅改动了 Dart 代码，请直接执行 .\scripts\release.ps1 -Patch 走三端热更新（免重装）；如确需发新底座包请加 -ForceRelease"
    }
  }
}

if ($Version -ne "") {
    throw "热更新补丁不要传 -Version，直接基于当前底座 $rawVersion 运行 -Patch"
  }
  if (-not (Test-Path "shorebird.yaml") -or ((Get-Content "shorebird.yaml" -Raw) -match "REPLACE_WITH_SHOREBIRD_APP_ID")) {
    throw "shorebird.yaml 尚未配置真实 app_id，请先执行 shorebird login && shorebird init --force"
  }
  if (git status --porcelain) {
    throw "检测到未提交改动，请先提交后再发布热更新补丁"
  }
  $headTags = @(git tag --points-at HEAD)
  if ($headTags -contains $tagName) {
    throw "当前提交已是底座版本 $tagName，无需重复推热更新补丁；请等有新的 Dart/资源提交后再运行 -Patch"
  }
  $patchTag = "patch-$tagName-$(Get-Date -Format 'yyyyMMddHHmmss')"
  git push
  git tag -a $patchTag -m "Hotfix patch for $rawVersion"
  git push origin $patchTag
  Write-Host "[hotfix] 已推送 $patchTag，GitHub Actions 将为底座 $rawVersion 并行下发 Android / macOS / Windows 热更新补丁。"
  exit 0
}

if ($Publish) {
  git add pubspec.yaml
  if (Test-Path "lib\core\app_version.dart") { git add lib\core\app_version.dart }
  $staged = git diff --cached --name-only
  if ($staged) {
    git commit -m "chore(release): 发布 $tagName"
    git push
  }
  git tag -a $tagName -m "Release $tagName" 2>$null
  git push origin $tagName
  Write-Host "[release] 已推送 $tagName，GitHub Actions 将自动并行打包 macOS / Windows / Android。"
  exit 0
}

flutter --no-version-check pub get
if (-not $SkipTests) {
  flutter --no-version-check analyze
  flutter --no-version-check test
}

$targetList = if ($Targets -eq "all" -or $Targets -eq "auto") { @("windows", "android") } else { $Targets -split "," }

if ($targetList -contains "windows" -or $targetList -contains "win") {
  Write-Host "[release] 开始打包 Windows x64..."
  flutter --no-version-check config --enable-windows-desktop | Out-Null
  flutter --no-version-check build windows --release --dart-define=APP_VERSION=$versionName
  $winReleaseDir = Join-Path $RootDir "build\windows\x64\runner\Release"
  $zipOut = Join-Path $outDir "your-cinema-$tagName-windows-x64.zip"
  if (Test-Path $zipOut) { Remove-Item $zipOut -Force }
  Compress-Archive -Path "$winReleaseDir\*" -DestinationPath $zipOut -CompressionLevel Optimal
}

if ($targetList -contains "android") {
  Write-Host "[release] 开始打包 Android..."
  $apkDir = Join-Path $RootDir "build\app\outputs\flutter-apk"
  $aabPath = Join-Path $RootDir "build\app\outputs\bundle\release\app-release.aab"

  flutter --no-version-check build apk --release --split-per-abi --dart-define=APP_VERSION=$versionName
  flutter --no-version-check build apk --release --dart-define=APP_VERSION=$versionName

  if (Test-Path $aabPath) { Remove-Item $aabPath -Force }
  $prevPref = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  flutter --no-version-check build appbundle --release --dart-define=APP_VERSION=$versionName
  $aabExit = $LASTEXITCODE
  $ErrorActionPreference = $prevPref
  if ($aabExit -ne 0 -and -not (Test-Path $aabPath)) {
    throw "Android AAB 构建失败"
  }
  if (Test-Path "$apkDir\app-arm64-v8a-release.apk") {
    Copy-Item "$apkDir\app-arm64-v8a-release.apk" "$outDir\your-cinema-$tagName-android-arm64-v8a.apk" -Force
  }
  if (Test-Path "$apkDir\app-release.apk") {
    Copy-Item "$apkDir\app-release.apk" "$outDir\your-cinema-$tagName-android-universal.apk" -Force
  }
  if (Test-Path $aabPath) {
    Copy-Item $aabPath "$outDir\your-cinema-$tagName-android.aab" -Force
  }
}

$prevTag = (git describe --tags --abbrev=0 "HEAD^" --match "v*" 2>$null)
$range = if ($prevTag) { "$prevTag..HEAD" } else { "HEAD" }
$commits = git log --no-merges --pretty=format:"- %s (%h)" $range
$notesHeader = if ($prevTag) { "## 更新日志（$prevTag -> $tagName）" } else { "## 更新日志（$tagName）" }
$notesBody = @($notesHeader, "", $commits)
if ($prevTag) {
  $notesBody += ""
  $notesBody += "完整提交对比: https://github.com/xygodcyx/your-cinema/compare/$prevTag...$tagName"
}
$notesBody | Set-Content (Join-Path $outDir "RELEASE_NOTES.md") -Encoding UTF8

$sumFile = Join-Path $outDir "SHA256SUMS.txt"
Get-ChildItem -Path $outDir -Filter "your-cinema-*" | ForEach-Object {
  $hash = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower()
  "$hash  $($_.Name)"
} | Set-Content $sumFile -Encoding UTF8

Write-Host "[release] 打包完成："
Get-ChildItem $outDir | Format-Table Name, Length
