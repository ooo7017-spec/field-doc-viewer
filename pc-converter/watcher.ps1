# 현장 문서 PDF 변환기 - 대기 프로그램
# NAS 공유 폴더마다 있는 '.현장문서_PDF요청' 폴더를 2초마다 보고, 앱이 남긴 변환 요청을 처리한다.
$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $Here 'lib.ps1')
$LogFile = Join-Path $Here 'log.txt'
$QueueName = '.현장문서_PDF요청'
function Log([string]$m) {
  try {
    if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 2MB) {
      Move-Item -LiteralPath $LogFile -Destination ($LogFile + '.old') -Force
    }
    Add-Content -LiteralPath $LogFile -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $m) -Encoding UTF8
  } catch {}
}

# 한 번에 하나만 실행
$mutex = New-Object Threading.Mutex($false, 'Local\FieldDocPdfConverter')
if (-not $mutex.WaitOne(0)) { exit 0 }

$cfg = Get-Content -LiteralPath (Join-Path $Here 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$Nas = ([string]$cfg.nas).TrimEnd('\')
$timeoutMin = 10; if ($cfg.timeoutMinutes) { $timeoutMin = [int]$cfg.timeoutMinutes }
Log "변환기 시작 (NAS $Nas)"

# 첫 변환이 빠르도록 ZWCAD를 미리 띄워 최소화해 둔다 (config.json의 prelaunchZwcad=false면 안 함)
# 따로 떨어진 작업으로 돌린다: ZWCAD가 시작 창 등에서 멈춰도 요청 감시는 바로 시작되게
if ($cfg.prelaunchZwcad -ne $false -and -not (Get-Process -Name 'ZWCAD*' -ErrorAction SilentlyContinue)) {
  try {
    $null = Start-Job -ArgumentList $LogFile -ScriptBlock {
      param($LogFile)
      function JLog([string]$m) { try { Add-Content -LiteralPath $LogFile -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $m) -Encoding UTF8 } catch {} }
      try {
        $zwPre = New-Object -ComObject 'ZWCAD.Application'
        for ($i = 0; $i -lt 60; $i++) { try { $null = $zwPre.Documents.Count; break } catch { Start-Sleep -Seconds 1 } }
        try { $zwPre.Visible = $true; $zwPre.WindowState = 2 } catch {}
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($zwPre)
        JLog 'ZWCAD를 미리 띄워 둠 (최소화)'
      } catch { JLog "ZWCAD 미리 띄우기 실패(무시): $($_.Exception.Message)" }
    }
  } catch { Log "ZWCAD 미리 띄우기 시작 실패(무시): $($_.Exception.Message)" }
}

function Get-Shares {
  if ($cfg.shares -and @($cfg.shares).Count -gt 0) { return @($cfg.shares) }
  $out = & net view $Nas 2>$null
  $list = @()
  foreach ($line in $out) {
    $m = [regex]::Match([string]$line, '^(\S.*?)\s{2,}(Disk|디스크)\b')
    if ($m.Success) { $list += $m.Groups[1].Value.Trim() }
  }
  return $list
}

function Send-Result([string]$Path, [string]$Status, [string]$Message, $Pdfs = @()) {
  Write-Json $Path ([ordered]@{ status = $Status; message = $Message; pdfs = @($Pdfs); finished = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ssK') })
}

function Send-Beat([bool]$Busy = $false) {
  foreach ($q in @($script:queues)) {
    try { Write-Json (Join-Path $q '_heartbeat.json') ([ordered]@{ time = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ssK'); pc = $env:COMPUTERNAME; busy = $Busy }) }
    catch { if (-not $script:beatErr[$q]) { Log "살아 있음 표시를 못 남김 ($q): $($_.Exception.Message)"; $script:beatErr[$q] = $true } }
  }
}

function Invoke-Request($File, [string]$Queue) {
  $id = $File.Name -replace '\.request\.json$', ''
  $resultPath = Join-Path $Queue ($id + '.result.json')
  try {
    $req = Get-Content -LiteralPath $File.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    $unc = ConvertTo-UncPath $Nas ([string]$req.path)
    if (-not (Test-Path -LiteralPath $unc)) { Send-Result $resultPath 'error' '도면 파일을 NAS에서 찾을 수 없어요.'; return }
    $dir = Split-Path -Parent $unc
    $base = [IO.Path]::GetFileNameWithoutExtension($unc)
    $pdf = Join-Path $dir ($base + '.pdf')
    if (-not $req.force -and (Test-Path -LiteralPath $pdf) -and
        (Get-Item -LiteralPath $pdf).LastWriteTime -ge (Get-Item -LiteralPath $unc).LastWriteTime) {
      Log "이미 최신 PDF가 있어 그대로 씀: $pdf"
      Send-Result $resultPath 'ok' '이미 만들어 둔 PDF가 있어요.' @((ConvertTo-DavPath $Nas $pdf))
      return
    }
    $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $Here 'convert-one.ps1') + '"'),
      '-Dwg', ('"' + $unc + '"'), '-ResultFile', ('"' + $resultPath + '"'), '-NasRoot', ('"' + $Nas + '"'))
    if ($cfg.visible) { $psArgs += '-Visible' }
    $start = Get-Date
    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $psArgs -WindowStyle Hidden -PassThru
    # 변환하는 동안에도 30초마다 살아 있음 표시를 남긴다 (앱이 "꺼져 있다"고 오해하지 않게)
    $deadline = $start.AddMinutes($timeoutMin); $done = $false
    while (-not $done -and (Get-Date) -lt $deadline) {
      $done = $p.WaitForExit(30000)
      if (-not $done) { Send-Beat $true }
    }
    if (-not $done) {
      try { $p.Kill() } catch {}
      Get-Process -Name 'ZWCAD*' -ErrorAction SilentlyContinue | Where-Object { $_.StartTime -gt $start } | Stop-Process -Force -ErrorAction SilentlyContinue
      Log "시간 초과로 중단: $unc"
      Send-Result $resultPath 'error' "변환이 ${timeoutMin}분 안에 끝나지 않았어요. 도면이 아주 크거나, ZWCAD에 확인 창이 떠 있을 수 있어요."
    } elseif (-not (Test-Path -LiteralPath $resultPath)) {
      Send-Result $resultPath 'error' '변환기가 결과를 남기지 못했어요. 사무실 PC의 상태보기로 기록을 확인해 주세요.'
    }
  } catch {
    Log "요청 처리 오류: $_"
    try { Send-Result $resultPath 'error' ([string]$_.Exception.Message) } catch {}
  } finally {
    Remove-Item -LiteralPath $File.FullName -Force -ErrorAction SilentlyContinue
  }
}

$shares = @(); $sharesAt = [datetime]::MinValue; $beatAt = [datetime]::MinValue; $lastQKey = $null; $beatErr = @{}
while ($true) {
  try {
    if (((Get-Date) - $sharesAt).TotalMinutes -ge 10 -or $shares.Count -eq 0) {
      $shares = @(Get-Shares); $sharesAt = Get-Date
      if ($shares.Count -eq 0) { Log "NAS($Nas) 공유 폴더 목록을 못 읽었어요. 탐색기에서 NAS를 한 번 열어 로그인해 주세요." }
    }
    $queues = @()
    if ($cfg.queueParent) {
      $q = Join-Path ([string]$cfg.queueParent) $QueueName
      if (-not (Test-Path -LiteralPath $q)) { try { New-Item -ItemType Directory -Path $q -Force | Out-Null } catch {} }
      if (Test-Path -LiteralPath $q) { $queues += $q }
    }
    foreach ($s in $shares) {
      $q = $Nas + '\' + $s + '\' + $QueueName
      if (Test-Path -LiteralPath $q) {
        $queues += $q
        # 윈도우 탐색기에서 안 보이게 숨김 표시 (NAS 설정에 따라 안 될 수도 있음)
        try { $it = Get-Item -LiteralPath $q -Force; if (-not ($it.Attributes -band [IO.FileAttributes]::Hidden)) { $it.Attributes = $it.Attributes -bor [IO.FileAttributes]::Hidden } } catch {}
      }
    }
    $qKey = ($queues -join ' | ')
    if ($qKey -ne $lastQKey) {
      if ($queues.Count -gt 0) { Log ("요청 폴더 $($queues.Count)곳 감시 중: " + $qKey) } else { Log '감시할 요청 폴더가 아직 없어요 (앱에서 처음 변환을 누르면 생겨요)' }
      $lastQKey = $qKey
    }
    if (((Get-Date) - $beatAt).TotalSeconds -ge 60) {
      Send-Beat $false
      $beatAt = Get-Date
    }
    foreach ($q in $queues) {
      $reqs = @(Get-ChildItem -LiteralPath $q -Filter '*.request.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)
      foreach ($r in $reqs) { Invoke-Request $r $q; $beatAt = [datetime]::MinValue }
    }
  } catch { Log "오류: $_" }
  Start-Sleep -Seconds 2
}
