param(
  [string]$Targets = "windows",
  [string]$Version = "",
  [switch]$SkipTests,
  [switch]$Publish
)

$ErrorActionPreference = "Stop"
$RootDir = Split-Path -Parent $PSScriptRoot
Set-Location $RootDir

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

if ($Publish) {
  git add pubspec.yaml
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
  flutter --no-version-check build windows --release
  $winReleaseDir = Join-Path $RootDir "build\windows\x64\runner\Release"
  $zipOut = Join-Path $outDir "your-cinema-$tagName-windows-x64.zip"
  if (Test-Path $zipOut) { Remove-Item $zipOut -Force }
  Compress-Archive -Path "$winReleaseDir\*" -DestinationPath $zipOut -CompressionLevel Optimal
}

if ($targetList -contains "android") {
  Write-Host "[release] 开始打包 Android..."
  $apkDir = Join-Path $RootDir "build\app\outputs\flutter-apk"
  $aabPath = Join-Path $RootDir "build\app\outputs\bundle\release\app-release.aab"

  flutter --no-version-check build apk --release --split-per-abi
  flutter --no-version-check build apk --release

  if (Test-Path $aabPath) { Remove-Item $aabPath -Force }
  $prevPref = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  flutter --no-version-check build appbundle --release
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

$sumFile = Join-Path $outDir "SHA256SUMS.txt"
Get-ChildItem -Path $outDir -Filter "your-cinema-*" | ForEach-Object {
  $hash = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower()
  "$hash  $($_.Name)"
} | Set-Content $sumFile -Encoding UTF8

Write-Host "[release] 打包完成："
Get-ChildItem $outDir | Format-Table Name, Length
