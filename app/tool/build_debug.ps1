#Requires -Version 7.0
<#
.SYNOPSIS
在本机构建调试包，只留最新的一份，版本号带上当前提交编号。

.DESCRIPTION
构建产物整理到仓库根目录的 build/debug/，每次构建前清掉，目录里只剩这一次的
安装包、哈希与说明，装到手机上时不会拿错包。版本串读 pubspec.yaml 的 version，
按 debug 构建的打法加 -dev，再接上 HEAD 提交的前 7 位，例如 0.5.0-dev+393ff0f；
app/ 下还有未提交改动时再加 -dirty，表示这一版不是任何一个提交的内容。

构建时把提交编号、工作区状态与产物路径写进 app/android/last_build.json，供人
查看。编号本身由本脚本和 Gradle 各自从 git 现读：直接跑 `android/gradlew
assembleDebug`、Android Studio 或 `flutter run` 时取当前 HEAD，不读上一次构建
留下的旧编号。

服务地址：本机模拟器要用 http://10.0.2.2:8080 连本机的服务器，开发包默认连的
是线上实例，所以目标里有模拟器时自动带上。用 -ServerUrl 指定线上实例或局域网
地址；不想覆盖时用 -NoServerUrl。

.EXAMPLE
pwsh tool/build_debug.ps1
# 只打 arm64、装到已经连上的真机：
pwsh tool/build_debug.ps1 -Install
# 模拟器联调：走本机的服务器。
pwsh tool/build_debug.ps1 -ServerUrl http://10.0.2.2:8080 -Install
# 带错误上报构建：先在当前终端设置 SENTRY_DSN，构建摘要只记是否配置，不打印值。
#   $env:SENTRY_DSN = 'https://<key>@zhixin.chensiyuan.work/errors/1'
#   pwsh tool/build_debug.ps1
#>
[CmdletBinding()]
param(
  # 目标架构，默认与 CI 一致只出 arm64；模拟器要 x86_64 时写 android-x64。
  [string[]]$TargetPlatform = @('android-arm64'),
  # 构建之后覆盖到设备上；不指定设备时取已连上的第一台。
  [switch]$Install,
  [string]$Device,
  # 覆盖开发包默认连的知新服务地址，例如 http://10.0.2.2:8080。
  [string]$ServerUrl,
  # 不写服务地址，开发包连线上实例，登录已有账号。
  [switch]$NoServerUrl,
  # 错误上报的 GlitchTip 项目 DSN；默认读环境变量 SENTRY_DSN，空着时只写本机诊断。
  [string]$SentryDsn = $env:SENTRY_DSN
)

$ErrorActionPreference = 'Stop'

$appDir = Split-Path -Parent $PSScriptRoot
$rootDir = Split-Path -Parent $appDir
$localProperties = Join-Path $appDir 'android\local.properties'
# Gradle 读这个文件，路径由本脚本维护；文件名以 .tmp 结尾，构建系统把它当临时文件。
$lastBuildFile = Join-Path $appDir 'android\last_build.json'
$outputDir = Join-Path $rootDir 'build\debug'

function Get-PropertyValue {
  param([string]$Path, [string]$Key)
  if (-not (Test-Path $Path)) { return $null }
  $line = Get-Content $Path |
    Where-Object { $_ -match "^\s*$([regex]::Escape($Key))\s*=" } |
    Select-Object -First 1
  if (-not $line) { return $null }
  $value = ($line -split '=', 2)[1].Trim()
  # local.properties 里的 Windows 路径写成反斜杠双写。
  return $value -replace '\\\\', '\'
}

function Resolve-Flutter {
  $command = Get-Command flutter -ErrorAction SilentlyContinue
  if ($command) { return $command.Source }
  $sdk = Get-PropertyValue -Path $localProperties -Key 'flutter.sdk'
  if ($sdk) {
    $candidate = Join-Path $sdk 'bin\flutter.bat'
    if (Test-Path $candidate) { return $candidate }
  }
  throw '找不到 flutter：把它加进 PATH，或者在 app/android/local.properties 里写好 flutter.sdk。'
}

function Resolve-AndroidSdk {
  foreach ($name in 'ANDROID_HOME', 'ANDROID_SDK_ROOT') {
    $value = [Environment]::GetEnvironmentVariable($name)
    if ($value -and (Test-Path $value)) { return $value }
  }
  $sdk = Get-PropertyValue -Path $localProperties -Key 'sdk.dir'
  if ($sdk -and (Test-Path $sdk)) { return $sdk }
  throw '找不到 Android SDK：设置 ANDROID_HOME，或者在 app/android/local.properties 里写好 sdk.dir。'
}

# 提交编号读不出来时只给警告：靠提交来源日志还原崩溃栈时缺的就是这一串，越早发现越好。
# 用 git.exe 的完整路径，免得按 PATH 里的命令做别名解析。
function Get-CurrentCommit {
  $git = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue |
    Select-Object -First 1
  if (-not $git) {
    Write-Warning '找不到 git，这一版不带提交号；提交编号是还原崩溃栈的依据，装之前先修好。'
    return ''
  }
  # 先把输出收进数组再看退出码：管道直接接 Select-Object -First 1 时命令会被提前停掉，
  # $LASTEXITCODE 拿不到这一次调用的值，PowerShell 7.7 上读到的是空串。
  $output = @(& $git.Source -C $rootDir rev-parse --short=7 HEAD 2>$null)
  $exitCode = $LASTEXITCODE
  $commit = ($output | Select-Object -First 1)
  if ($exitCode -ne 0 -or -not "$commit".Trim()) {
    Write-Warning '读不到当前提交编号，这一版不带提交号（检查是否在 git 仓库里）。'
    return ''
  }
  return "$commit".Trim()
}

# app/ 下已跟踪文件的未提交改动：未跟踪的临时文件与构建产物不算，服务器目录的
# 改动也不影响这一份安装包。构建脚本和 Gradle 用同一套判据，两边的标签才一致。
function Test-WorktreeDirty {
  $git = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue |
    Select-Object -First 1
  if (-not $git) { return $false }
  $output = @(& $git.Source -C $rootDir status --porcelain --untracked-files=no -- app 2>$null)
  return $LASTEXITCODE -eq 0 -and $output.Count -gt 0
}

$flutter = Resolve-Flutter
$commit = Get-CurrentCommit
$versionFull = (Get-Content (Join-Path $appDir 'pubspec.yaml') |
  Where-Object { $_ -match '^version:\s*\S' } |
  Select-Object -First 1) -replace '^version:\s*', ''
if (-not $versionFull) { throw 'pubspec.yaml 里没有 version 一行。' }
$versionBase = ($versionFull -split '\+', 2)[0]
$dirty = if ($commit) { Test-WorktreeDirty } else { $false }
$versionLabel = if ($commit) {
  "$versionBase-dev+$commit$(if ($dirty) { '-dirty' } else { '' })"
} else {
  "$versionBase-dev"
}

if (-not $NoServerUrl -and -not $ServerUrl -and
  ($TargetPlatform -contains 'android-x64' -or $TargetPlatform -contains 'android-x86')) {
  $ServerUrl = 'http://10.0.2.2:8080'
  Write-Host '目标里有模拟器：开发包连本机的服务器 http://10.0.2.2:8080，登录账户记在模拟器里。'
}

# 只留最新的一份：先清目录，构建失败时也不留着旧包冒充这一版。
if (Test-Path $outputDir) { Remove-Item -LiteralPath $outputDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $outputDir | Out-Null

$defines = @('--debug')
foreach ($platform in $TargetPlatform) { $defines += @('--target-platform', $platform) }
# 提交编号走 --dart-define：flutter 把它和其他 --dart-define 一起交给 Gradle，服务地址
# 同时给的时候不会互相顶掉。工作区状态一并传过去，界面上的版本串才和这里一致。
if ($commit) {
  $defines += "--dart-define=ZHIXIN_COMMIT=$commit"
  $defines += "--dart-define=ZHIXIN_COMMIT_DIRTY=$($dirty.ToString().ToLowerInvariant())"
}
if ($ServerUrl) {
  # http 地址只在显式开启明文联调的构建里可用，与 ServerClient 的判断一致。
  $defines += "--dart-define=ZHIXIN_SERVER_URL=$($ServerUrl.TrimEnd('/'))"
  if ($ServerUrl -match '^http://') { $defines += '--dart-define=ZHIXIN_ALLOW_INSECURE_SERVER=true' }
}
$reportingConfigured = -not [string]::IsNullOrWhiteSpace($SentryDsn)
if ($reportingConfigured) {
  # DSN 本身是给客户端打包的公开项目标识，这里只交给 flutter 的编译宏，不写进日志与摘要。
  $defines += "--dart-define=SENTRY_DSN=$($SentryDsn.Trim())"
} else {
  Write-Warning '未配置 SENTRY_DSN：这个调试包不会初始化错误上报，错误只写入本机 diagnostics.json，不上传 GlitchTip。'
}
$reportingSummary = if ($reportingConfigured) { '已配置（GlitchTip）' } else { '未配置（只写本机诊断）' }

Write-Host "构建调试包 $versionLabel（$($TargetPlatform -join '、')）……"
# 构建之前就把这一版的信息写下来，成功之后再补哈希与结束时间；这份文件供人查看
# 上一次构建用的是哪个提交，Gradle 不读它，直接构建时自己从 git 取 HEAD。
$startedAt = Get-Date
$lastBuild = @{
  commit = $commit
  dirty = $dirty
  server_url = $ServerUrl
  error_reporting = $reportingConfigured
  target_platform = ($TargetPlatform -join ',')
  apk_path = (Join-Path $outputDir "zhixin-debug-$versionLabel.apk")
  sha256 = ''
  version = $versionLabel
  started_at = $startedAt.ToUniversalTime().ToString('o')
  finished_at = ''
}
$lastBuild | ConvertTo-Json | Set-Content -LiteralPath $lastBuildFile -Encoding utf8NoBOM

Push-Location $appDir
try {
  & $flutter build apk @defines
  $built = $LASTEXITCODE -eq 0
} finally {
  Pop-Location
}
if (-not $built) { throw '构建失败，没有留下安装包；build/debug/ 已经清空。' }

$apk = Join-Path $appDir 'build\app\outputs\flutter-apk\app-debug.apk'
if (-not (Test-Path $apk)) { throw "构建命令成功，但没有找到 $apk。" }
$apkName = Split-Path -Leaf $lastBuild.apk_path
$apkPath = $lastBuild.apk_path
Move-Item -LiteralPath $apk -Destination $apkPath
$sha256 = (Get-FileHash -LiteralPath $apkPath -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -LiteralPath (Join-Path $outputDir "$apkName.sha256") -Value "$sha256  $apkName" -Encoding utf8NoBOM

$builtAt = Get-Date
$lastBuild.sha256 = $sha256
$lastBuild.finished_at = $builtAt.ToUniversalTime().ToString('o')
$lastBuild | ConvertTo-Json | Set-Content -LiteralPath $lastBuildFile -Encoding utf8NoBOM

$summary = @"
# 知新调试包 $versionLabel

| 项 | 值 |
|---|---|
| 版本 | $versionLabel |
| 提交 | $commit$(if ($dirty) { '（工作区有未提交改动）' } else { '' }) |
| 服务地址 | $(if ($ServerUrl) { $ServerUrl } else { '线上实例（默认）' }) |
| 错误上报 | $reportingSummary |
| 目标 | $($TargetPlatform -join '、') |
| 大小 | $([math]::Round((Get-Item $apkPath).Length / 1MB, 1)) MB |
| SHA-256 | $sha256 |
| 构建于 | $($builtAt.ToString('yyyy-MM-dd HH:mm:ss')) |

安装包 $apkName 与 .sha256 都在 build/debug/，下一次构建会删掉这一份。
"@
Set-Content -LiteralPath (Join-Path $outputDir 'build.md') -Value $summary -Encoding utf8NoBOM

Write-Host "调试包：$apkPath"
Write-Host "版本 $versionLabel，提交 $commit$(if ($dirty) { '（工作区有未提交改动）' } else { '' })，SHA-256 $sha256"

if (-not $Install) { return }

$sdk = Resolve-AndroidSdk
$adb = Join-Path $sdk 'platform-tools\adb.exe'
$adbTarget = @()
if ($Device) {
  $adbTarget = @('-s', $Device)
} else {
  $ready = (& $adb devices 2>$null | Select-Object -Skip 1 | Where-Object { $_ -match '^(\S+)\s+device$' })
  if (-not $ready) { throw '没有已连上的设备：先启动模拟器或者插上真机并打开 USB 调试，再用 -Device 指定。' }
  $adbTarget = @('-s', ($ready | Select-Object -First 1).Split()[0])
}
# 覆盖同一个应用的旧安装，数据保留；首次安装到新设备时就是全新的一份。
& $adb @adbTarget install -r $apkPath
if ($LASTEXITCODE -ne 0) { throw '安装失败，安装包保留在 build/debug/。' }
Write-Host "已装到 $($adbTarget -join ' ')。"
