param(
  [Parameter(Mandatory = $true)][string]$Tag,
  [Parameter(Mandatory = $true)][string[]]$Scenarios,
  [int]$Repeat = 1,
  [string]$Date = (Get-Date -Format 'yyyy-MM-dd'),
  [string]$Serial = $env:ADB_SERIAL
)

# 每个样本前重启一次应用，等空闲预热走完再开始采样，用来压掉跨场景残留与首开准备的影响。
# 用法见同目录的 sample-repeat.md。
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
Set-Location $root
if ($Serial) {
  $env:ANDROID_SERIAL = $Serial
  $env:ADB_SERIAL = $Serial
} else {
  Remove-Item Env:ANDROID_SERIAL -ErrorAction SilentlyContinue
  Remove-Item Env:ADB_SERIAL -ErrorAction SilentlyContinue
}

foreach ($s in $Scenarios) {
  New-Item -ItemType Directory -Force "app/tool/perf/results/$Date/$Tag" | Out-Null
  for ($i = 1; $i -le $Repeat; $i++) {
    adb shell am force-stop com.zhixin.app | Out-Null
    adb logcat -c
    adb shell input keyevent KEYCODE_WAKEUP | Out-Null
    adb shell am start -n com.zhixin.app/.MainActivity | Out-Null
    $url = $null
    for ($try = 0; $try -lt 30 -and -not $url; $try++) {
      Start-Sleep -Milliseconds 400
      $line = (adb logcat -d 2>$null).Split("`n") |
        Where-Object { $_ -match 'Dart VM service is listening on ' } |
        Select-Object -Last 1
      if ($line -and ($line -match '(http://\S+)')) { $url = $Matches[1] }
    }
    if (-not $url) { Write-Output "NO_VM_SERVICE $s-$i"; continue }
    $port = ([uri]$url).Port
    adb forward "tcp:$port" "tcp:$port" | Out-Null
    Start-Sleep -Seconds 6
    # 锁屏时应用不产生帧，先收起钥匙屏并确认应用在前台。
    $focus = (adb shell dumpsys window 2>$null | Select-String 'mCurrentFocus').Line
    if ($focus -notmatch 'com\.zhixin\.app') {
      adb shell wm dismiss-keyguard | Out-Null
      adb shell am start -n com.zhixin.app/.MainActivity | Out-Null
      Start-Sleep -Seconds 2
    }
    $env:VM = $url
    $out = "app/tool/perf/results/$Date/$Tag/$s-$i.json"
    node app/tool/perf/perf.mjs $s 9 > $out
    try {
      $r = Get-Content $out -Raw | ConvertFrom-Json
      Write-Output ("{0}/{1}-{2} frames={3} p95={4} max={5} overR={6} overUI={7}" -f $Tag, $s, $i, $r.frames, $r.raster.p95, $r.raster.max, $r.raster.over, $r.build.over)
    } catch {
      Write-Output ("{0}/{1}-{2} BAD_RESULT" -f $Tag, $s, $i)
    }
  }
}
