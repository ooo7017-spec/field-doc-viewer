# 현장 문서 PDF 변환기 - 도면(DWG) 하나를 ZWCAD로 PDF 만들기
#
# 출력 기준 (자동)
#  1) 배치(레이아웃) 탭에 그린 내용이 있으면: 탭마다 한 페이지 (각 탭의 출력 설정 그대로, 장치만 PDF로)
#  2) 배치가 없으면: 모델에서 도곽(반복되는 큰 블록·외부참조, A 계열 비율의 큰 사각형)을 찾아 도곽마다 한 페이지
#     도곽 크기가 A0~A4 x 표준 축척(1/100 등)에 맞으면 그 축척 그대로 출력 → 앱에서 1/N 축척 입력이 맞는다
#  3) 그래도 못 찾으면: 모델 전체를 A1 한 장
# 여러 페이지는 PDF 하나로 합친다 (qpdf). 원본 DWG는 읽기 전용으로 열고 저장하지 않는다.
param(
  [Parameter(Mandatory = $true)] [string]$Dwg,
  [string]$OutPdf = '',
  [string]$ResultFile = '',
  [string]$NasRoot = '',
  [switch]$Visible
)
$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $Here 'lib.ps1')
$LogFile = Join-Path $Here 'log.txt'
function Log([string]$m) {
  $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $m
  try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch {}
  Write-Host $line
}

# 지금 하는 단계를 파일에 적어 둔다. 감시 프로그램이 한 단계가 너무 오래 걸리면 ZWCAD에 ESC를 보내 풀어 준다.
$script:StepFile = $null
function Set-Step([string]$name) {
  if (-not $script:StepFile) { return }
  try { Set-Content -LiteralPath $script:StepFile -Value $name -Encoding UTF8 } catch {}
}

# ZWCAD가 바쁠 때 COM 호출이 거절되면 잠시 뒤 다시 시도
function Invoke-Com([scriptblock]$Block, [int]$Seconds = 90) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ($true) {
    try { return (& $Block) }
    catch {
      $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }
      $busy = ($e.HResult -eq -2147418111) -or ($e.HResult -eq -2147417846) -or ("$e" -match 'RPC_E_CALL_REJECTED|RPC_E_SERVERCALL_RETRYLATER|0x80010001|0x8001010A')
      if ($busy -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500; continue }
      throw
    }
  }
}

function Get-ZwProgIds {
  $ids = @('ZWCAD.Application')
  try {
    $ids += @(Get-ChildItem -Path 'Registry::HKEY_CLASSES_ROOT' -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -like 'ZWCAD.Application.*' } |
        Sort-Object PSChildName -Descending | ForEach-Object { $_.PSChildName })
  } catch {}
  return $ids
}

$result = [ordered]@{ status = 'error'; message = ''; pdfs = @(); pages = 0; missingXrefs = @(); fontsReplaced = @(); finished = '' }
$zw = $null; $created = $false; $doc = $null
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('fdv_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null

try {
  if (-not (Test-Path -LiteralPath $Dwg)) { throw "도면 파일을 찾을 수 없어요: $Dwg" }
  $dwgDir = Split-Path -Parent $Dwg
  $base = [IO.Path]::GetFileNameWithoutExtension($Dwg)
  if (-not $OutPdf) { $OutPdf = Join-Path $dwgDir ($base + '.pdf') }
  Log "변환 시작: $Dwg"

  # ── ZWCAD 연결 ──
  # 이미 켜진 ZWCAD는 바로 찾고, 없을 때만 설치된 버전 목록(레지스트리 전체 검색, 몇 초 걸림)을 본다
  try { $zw = [Runtime.InteropServices.Marshal]::GetActiveObject('ZWCAD.Application') } catch {}
  if (-not $zw) {
    $ids = Get-ZwProgIds
    foreach ($id in $ids) { try { $zw = [Runtime.InteropServices.Marshal]::GetActiveObject($id); break } catch {} }
  }
  if (-not $zw) {
    foreach ($id in $ids) { try { $zw = New-Object -ComObject $id; $created = $true; break } catch { $lastErr = $_ } }
  }
  if (-not $zw) { throw "ZWCAD를 실행하지 못했어요. 이 PC에 ZWCAD가 설치되어 있는지 확인해 주세요. ($lastErr)" }
  Log ("ZWCAD 연결 (" + $(if ($created) { '새로 실행' } else { '이미 실행 중' }) + ")")

  # 도면을 열 때 뜨는 확인 창(글꼴 없음 등)을 자동으로 닫아 주는 감시를 따로 켠다
  $zwPids = @(Get-Process -Name 'ZWCAD*' -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
  $stopFlag = Join-Path $tmp 'stop.flag'
  $script:StepFile = Join-Path $tmp 'step.txt'
  Set-Step ''
  if ($zwPids.Count -gt 0) {
    $watchArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + (Join-Path $Here 'dialog-watch.ps1') + '"'),
      '-Pids', ($zwPids -join ','), '-LogFile', ('"' + $LogFile + '"'), '-StopFlag', ('"' + $stopFlag + '"'), '-StepFile', ('"' + $script:StepFile + '"'), '-ParentPid', $PID)
    try { $watcherProc = Start-Process -FilePath 'powershell.exe' -ArgumentList $watchArgs -WindowStyle Hidden -PassThru } catch { Log "  확인 창 감시를 켜지 못했어요: $_" }
  }

  # 새로 켠 ZWCAD가 준비될 때까지 기다리기 (최대 2분)
  Log '  ZWCAD 준비 기다리는 중'
  $readyBy = (Get-Date).AddMinutes(2)
  while ($true) {
    try { $null = $zw.Documents.Count; break } catch { if ((Get-Date) -gt $readyBy) { throw "ZWCAD가 2분 동안 응답하지 않아요. ZWCAD 화면에 창이 떠 있는지 확인해 주세요. ($_)" }; Start-Sleep -Seconds 1 }
  }
  if ($created) { try { Invoke-Com { $zw.Visible = [bool]$Visible } 30 | Out-Null } catch { Log "  화면 표시 설정 실패: $_" } }

  # 글꼴이 없어도 묻지 않고 대체 글꼴을 쓰게, 프록시 개체 알림은 끄기
  try {
    $cur = $zw.ActiveDocument
    if ($cur) {
      try { $fa = [string]$cur.GetVariable('FONTALT'); if ([string]::IsNullOrWhiteSpace($fa) -or $fa -eq '.') { $cur.SetVariable('FONTALT', 'txt.shx') } } catch {}
      try { $cur.SetVariable('PROXYNOTICE', 0) } catch {}
    }
  } catch {}

  Log '  도면 여는 중'
  $doc = Invoke-Com { $zw.Documents.Open($Dwg, $true) } 180
  Log '  도면 열림'
  # 출력은 백그라운드가 아니라 바로(끝날 때까지 기다리게)
  try { $doc.SetVariable('BACKGROUNDPLOT', 0) } catch {}
  # 도면을 열 때 자동으로 실행되는 리습 명령이 입력을 기다리고 있으면 ZWCAD가 다른 요청에 답하지 않는다.
  # 잠깐 기다렸다가 진행 중인 명령을 취소(Ctrl+C 두 번)한다.
  # 새로 켠 ZWCAD는 리습이 늦게 뜨기도 해서, 쉬는 상태가 될 때까지 ESC를 보내며 기다린다.
  function Test-ZwIdle {
    try { return [bool]$zw.GetZcadState().IsQuiescent } catch {}
    try { return [bool]$zw.GetAcadState().IsQuiescent } catch {}
    return $null
  }
  function Wait-ZwIdle([string]$why, [int]$sec = 30) {
    $t0 = Get-Date
    try { $doc.Activate() } catch {}
    while (((Get-Date) - $t0).TotalSeconds -lt $sec) {
      $q = Test-ZwIdle
      if ($q -eq $true) { return }
      if ($null -eq $q) {
        # 상태를 못 읽는 버전: 명령 취소만 한 번 보내고 넘어간다
        try { $doc.SendCommand([string][char]27 + [char]27) } catch {}
        Start-Sleep -Milliseconds 500
        return
      }
      try { $doc.SendCommand([string][char]27 + [char]27) } catch {}
      Start-Sleep -Milliseconds 700
    }
    Log "  ($why) ZWCAD가 ${sec}초 동안 바빠요. 그대로 진행"
  }
  Start-Sleep -Seconds 1
  try { Log '  진행 중인 명령 취소'; Invoke-Com { $doc.SendCommand([string][char]3 + [char]3) } 30 | Out-Null; Start-Sleep -Milliseconds 300 } catch { Log "  명령 취소 실패(무시): $_" }
  Wait-ZwIdle '도면 연 뒤' 20
  Invoke-Com { $doc.SetVariable('BACKGROUNDPLOT', 0) } | Out-Null

  # ── 외부참조: 경로가 다른 PC 기준이면 이름으로 찾아 다시 연결 ──
  $stopAt = [IO.Path]::GetPathRoot($Dwg)
  if ($NasRoot -and $Dwg.StartsWith($NasRoot, [StringComparison]::OrdinalIgnoreCase)) {
    $share = ($Dwg.Substring($NasRoot.TrimEnd('\').Length).TrimStart('\') -split '\\')[0]
    $stopAt = $NasRoot.TrimEnd('\') + '\' + $share
  }
  $missing = @()
  Log '  외부참조 확인 중'
  # 블록 하나를 보고 외부참조면 경로를 확인·다시 연결 (현재 범위에서 실행: . $checkXref)
  $checkXref = {
    param($b, $bn, $xp = $null, $bn2 = $null)
    if ($null -eq $xp) {
      $isX = $false; try { $isX = [bool]$b.IsXRef } catch {}
      if (-not $isX) { return }
      $xp = ''; try { $xp = [string]$b.Path } catch {}
    }
    Log "  외부참조: $xp"
    $found = Find-XrefFile $xp $dwgDir $stopAt ((Get-Date).AddSeconds(20))
    if (-not $found) { $missing += (Split-Path -Leaf $xp); Log "  외부참조 못 찾음: $xp"; return }
    $asWritten = $xp
    if (-not [IO.Path]::IsPathRooted($xp)) { $asWritten = Join-Path $dwgDir $xp }
    $sameFile = $false
    try { $sameFile = ((Resolve-Path -LiteralPath $asWritten -ErrorAction Stop).ProviderPath -eq $found) } catch {}
    if (-not $sameFile) {
      $ok = $false
      if (-not $b) {
        # 빠른 확인에서는 블록을 COM으로 묻지 않았다: 경로를 바꿔야 할 때만 찾는다
        foreach ($cand in @($bn, $bn2)) {
          if (-not $cand) { continue }
          try { $b = Invoke-Com { $doc.Blocks.Item($cand) } 10; $bn = $cand; break } catch {}
        }
      }
      try { Invoke-Com { $b.Path = $found } | Out-Null; Invoke-Com { $b.Reload() } | Out-Null; $ok = $true; Log "  외부참조 다시 연결: $xp → $found" }
      catch {
        # ZWCAD가 COM으로 경로 바꾸기를 지원하지 않는 경우: 명령(-XREF 경로)으로 바꾼다
        Log "  외부참조 경로 바꾸기를 명령으로 다시 시도: $xp ($($_.Exception.Message))"
        try {
          $lq = { param($t) '"' + ($t -replace '\\', '\\' -replace '"', '\"') + '"' }
          $cmd = '(command "._-XREF" "_P" ' + (& $lq $bn) + ' ' + (& $lq $found) + ')(command "._-XREF" "_R" ' + (& $lq $bn) + ')' + "`n"
          Invoke-Com { $doc.SendCommand($cmd) } 60 | Out-Null
          Wait-ZwIdle '외부참조 다시 연결' 30
          $now = ''; try { $now = [string]$b.Path } catch {}
          if ($now -ieq $found) { $ok = $true; Log "  외부참조 다시 연결(명령): $xp → $found" }
          else { Log "  외부참조 다시 연결 실패(명령 후 경로: $now)" }
        } catch { Log "  외부참조 다시 연결 실패: $xp ($($_.Exception.Message))" }
      }
      if (-not $ok) { $missing += (Split-Path -Leaf $xp) }
    }
  }
  # 빠른 길: ZWCAD 안에서 리습으로 외부참조 이름만 뽑는다 (블록 수백 개를 하나씩 묻지 않음)
  $fastDone = $false
  $blocks = $null
  try {
    $xf = Join-Path $env:PUBLIC ('fdv_xref_' + [guid]::NewGuid().ToString('N') + '.txt')
    $lisp = '(progn (setq fdvf (open "' + ($xf -replace '\\', '/') + '" "w") fdvb (tblnext "BLOCK" T))' +
      '(while fdvb (if (= 4 (logand 4 (cdr (assoc 70 fdvb)))) (write-line (strcat (cdr (assoc 2 fdvb)) "\t" (if (assoc 1 fdvb) (cdr (assoc 1 fdvb)) "")) fdvf)) (setq fdvb (tblnext "BLOCK")))' +
      '(write-line "<<FDV-END>>" fdvf) (close fdvf) (setq fdvf nil fdvb nil) (princ))' + "`n"
    Invoke-Com { $doc.SendCommand($lisp) } 30 | Out-Null
    $until = (Get-Date).AddSeconds(15); $bytes = $null
    while ((Get-Date) -lt $until) {
      if (Test-Path -LiteralPath $xf) {
        try { $bytes = [IO.File]::ReadAllBytes($xf) } catch { $bytes = $null }
        if ($bytes -and [Text.Encoding]::ASCII.GetString($bytes).Contains('<<FDV-END>>')) { break }
      }
      Start-Sleep -Milliseconds 200
    }
    Remove-Item -LiteralPath $xf -Force -ErrorAction SilentlyContinue
    if (-not $bytes -or -not [Text.Encoding]::ASCII.GetString($bytes).Contains('<<FDV-END>>')) { throw '리습 결과 파일이 안 생김' }
    # 한 줄 = 블록 이름 <탭> 외부참조 경로. 블록마다 COM으로 묻지 않는다 (ZWCAD가 바쁘면 한 번에 수십 초씩 걸림)
    $lines = @(([Text.Encoding]::Default.GetString($bytes)) -split "`r?`n" | Where-Object { $_ -and $_ -ne '<<FDV-END>>' })
    $lines8 = @(([Text.Encoding]::UTF8.GetString($bytes)) -split "`r?`n" | Where-Object { $_ -and $_ -ne '<<FDV-END>>' })
    Log "  외부참조 $($lines.Count)개 (빠른 확인)"
    for ($k = 0; $k -lt $lines.Count; $k++) {
      $parts = $lines[$k] -split "`t", 2
      $parts8 = @('', ''); if ($k -lt $lines8.Count) { $parts8 = $lines8[$k] -split "`t", 2 }
      $xpath = if ($parts.Count -gt 1) { $parts[1] } else { '' }
      # 경로를 ANSI로 읽어 못 찾으면 UTF-8로 읽은 쪽을 쓴다
      if ($parts8.Count -gt 1 -and $parts8[1] -ne $xpath -and -not (Find-XrefFile $xpath $dwgDir $stopAt ((Get-Date).AddSeconds(5)))) { $xpath = $parts8[1] }
      . $checkXref $null $parts[0] $xpath $parts8[0]
    }
    $fastDone = $true
  } catch { Log "  빠른 외부참조 확인 실패, 하나씩 확인: $($_.Exception.Message)"; $missing = @() }
  if (-not $fastDone) {
  $blocks = @(Invoke-Com { $doc.Blocks })
  Log "  블록 $($blocks.Count)개"
  $bi = 0
  foreach ($b in $blocks) {
    $bi++
    $bn = ''; try { $bn = [string]$b.Name } catch {}
    if ($bi % 25 -eq 1) { Log "  블록 확인 $bi/$($blocks.Count) ($bn)" }
    if ($bn.StartsWith('*')) { continue }   # 모델·배치·이름 없는 블록은 외부참조가 아님
    . $checkXref $b $bn
  }
  }
  $result.missingXrefs = @($missing | Select-Object -Unique)
  Log '  외부참조 확인 끝'

  # ── 글꼴: 없는 글꼴이 하나라도 있으면 모든 글꼴을 맑은 고딕으로 (원본은 저장 안 함) ──
  try {
    $dirs = @($dwgDir, (Join-Path $env:WINDIR 'Fonts'), (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts'))
    try { $dirs += @(([string]$zw.Preferences.Files.SupportPath) -split ';') } catch {}
    try { $zwDir = [string]$zw.Path; $dirs += @($zwDir, (Join-Path $zwDir 'Fonts'), (Join-Path $zwDir 'FONTS')) } catch {}
    $styles = @(Invoke-Com { $doc.TextStyles })
    $missingFonts = @()
    foreach ($st in $styles) {
      foreach ($ff in @([string]$st.fontFile, [string]$st.BigFontFile)) {
        if (-not (Test-FontAvailable $ff $dirs)) { $missingFonts += (Split-Path -Leaf $ff) }
      }
    }
    $missingFonts = @($missingFonts | Select-Object -Unique)
    if ($missingFonts.Count -gt 0) {
      Log ('  없는 글꼴: ' + ($missingFonts -join ', ') + ' → 모든 글꼴을 맑은 고딕으로 바꿔 출력')
      foreach ($st in $styles) {
        try { $st.fontFile = 'malgun.ttf'; try { $st.BigFontFile = '' } catch {} } catch { Log "  글꼴 바꾸기 실패($($st.Name)): $_" }
      }
      try { Invoke-Com { $doc.Regen(1) } 120 | Out-Null } catch {}
      $result.fontsReplaced = $missingFonts
    }
  } catch { Log "  글꼴 확인 중 오류(무시): $_" }

  # ── 꽉 찬 채움(솔리드 해치·그라데이션·SOLID)만 옅은 회색(254번)으로: 선을 덮지 않게. 무늬 해치는 그대로. 원본은 저장 안 함 ──
  function Test-FullFill($e) {
    try {
      $on = [string]$e.ObjectName
      if ($on -eq 'AcDbSolid') { return $true }
      if ($on -ne 'AcDbHatch') { return $false }
      if (([string]$e.PatternName).ToUpper() -eq 'SOLID') { return $true }
      try { if ([int]$e.HatchObjectType -eq 1) { return $true } } catch {}   # 그라데이션
    } catch {}
    return $false
  }
  $missingArg = [Reflection.Missing]::Value
  $hatchLight = $true
  try { $cfgFile = Join-Path $Here 'config.json'; if (Test-Path $cfgFile) { $c = Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json; if ($c.hatchLight -eq $false) { $hatchLight = $false } } } catch {}
  if ($hatchLight) {
    Log '  꽉 찬 채움을 옅은 회색으로 바꾸는 중'
    $hn = 0
    $ss = $null
    try {
      # 솔리드 해치(무늬 이름 SOLID)와 SOLID 면만 필터로 한 번에 고르고, 하나씩 검사하지 않는다
      Wait-ZwIdle '채움 고르기 전' 20
      Set-Step '꽉 찬 채움 고르기'
      $ss = $doc.SelectionSets.Add('FDVH' + (Get-Random))
      $codes = [int16[]]@(-4, -4, 0, 2, -4, 0, -4)
      $vals = [object[]]@('<OR', '<AND', 'HATCH', 'SOLID', 'AND>', 'SOLID', 'OR>')
      $ss.Select(5, $missingArg, $missingArg, $codes, $vals)
      $cnt = [int]$ss.Count
      Set-Step ''
      Log "  꽉 찬 채움 ${cnt}개"
      # 잠긴 레이어의 개체는 색을 못 바꾸므로 잠금을 풀어 둔다 (원본은 저장하지 않음)
      if ($cnt -gt 0) {
        $unl = 0
        try { foreach ($ly in $doc.Layers) { try { if ([bool]$ly.Lock) { $ly.Lock = $false; $unl++ } } catch {} } } catch {}
        if ($unl -gt 0) { Log "  잠긴 레이어 ${unl}개 잠시 풀기" }
      }
      $firstErr = $null
      for ($i = 0; $i -lt $cnt; $i++) {
        if ($i -gt 0 -and $i % 1000 -eq 0) { Log "  채움 $i/$cnt" }
        $e = $null
        try { $e = $ss.Item($i) } catch { if (-not $firstErr) { $firstErr = "개체 읽기: $($_.Exception.Message)" }; continue }
        $done = $false
        try { $e.Color = 254; $done = $true } catch { if (-not $firstErr) { $firstErr = "Color: $($_.Exception.Message)" } }
        if (-not $done) {
          try { $tc = $e.TrueColor; $tc.ColorIndex = 254; $e.TrueColor = $tc; $done = $true } catch { if (-not $firstErr) { $firstErr = "TrueColor: $($_.Exception.Message)" } }
        }
        if (-not $done) {
          try { $e.Layer = '0'; $e.Color = 254; $done = $true } catch {}
        }
        if ($done) { $hn++ }
      }
      if ($firstErr -and $hn -lt $cnt) { Log "  채움 색 바꾸기 실패 예: $firstErr" }
    } catch { Log "  채움 찾기 실패(건너뜀): $($_.Exception.Message)" }
    finally { Set-Step ''; if ($ss) { try { $ss.Delete() } catch {} } }
    # 블록 안 채움까지 바꾸는 건 오래 걸려서 설정(hatchInBlocks)을 켰을 때만
    $inBlocks = $false
    try { if ($c -and $c.hatchInBlocks) { $inBlocks = $true } } catch {}
    $seen = 0
    if ($inBlocks) {
      if (-not $blocks) { $blocks = @(Invoke-Com { $doc.Blocks }) }
      foreach ($b in $blocks) {
        if ($seen -gt 30000) { Log '  블록 안 개체가 너무 많아 일부만 바꿨어요'; break }
        try {
          $bn = [string]$b.Name
          $up = $bn.ToUpper()
          if ($up.StartsWith('*MODEL_SPACE') -or $up.StartsWith('*PAPER_SPACE') -or $up.StartsWith('*D')) { continue }
          if ([bool]$b.IsXRef -or [bool]$b.IsLayout) { continue }
          foreach ($e in $b) {
            $seen++
            try { if (Test-FullFill $e) { $e.color = 254; $hn++ } } catch {}
          }
        } catch {}
      }
    }
    Log "  꽉 찬 채움 ${hn}개를 옅은 회색으로 (무늬 해치는 그대로)"
  }

  # ── PDF 출력 장치 ──
  Log '  출력 장치 찾는 중'
  $modelLayout = Invoke-Com { $doc.ModelSpace.Layout }
  Invoke-Com { $modelLayout.RefreshPlotDeviceInfo() } | Out-Null
  $devices = @(Invoke-Com { $modelLayout.GetPlotDeviceNames() })
  $pdfDevices = @($devices | Where-Object { $_ -match 'PDF' })
  $device = $null
  foreach ($pat in @('High Quality', 'General', 'DWG To PDF', 'PDF')) {
    $device = $pdfDevices | Where-Object { $_ -match [regex]::Escape($pat) } | Select-Object -First 1
    if ($device) { break }
  }
  if (-not $device) { throw ('ZWCAD에서 PDF 출력 장치를 찾지 못했어요. 장치 목록: ' + ($devices -join ', ')) }
  Log "  출력 장치: $device"

  # 흑백 출력: 설정(plotStyle)이 없으면 회색조(grayscale.ctb). 완전 흑백은 monochrome.ctb
  # 변환기 전용 출력 스타일(fdv_gray.ctb: 선은 검정, 254번 색 채움만 옅은 회색)을 ZWCAD 출력 스타일 폴더에 넣어 둔다
  $ctbSrc = Join-Path $Here 'fdv_gray.ctb'
  if (Test-Path -LiteralPath $ctbSrc) {
    $psDirs = @()
    try { $psDirs += @(([string]$zw.Preferences.Files.PrinterStyleSheetPath) -split ';' | Where-Object { $_ }) } catch {}
    try { $psDirs += @(Get-ChildItem -Path (Join-Path $env:APPDATA 'ZWSoft') -Recurse -Directory -Depth 6 -ErrorAction SilentlyContinue | Where-Object { $_.Name -ieq 'PlotStyles' } | ForEach-Object { $_.FullName }) } catch {}
    $copied = 0
    foreach ($d in ($psDirs | Select-Object -Unique)) {
      try { if (Test-Path -LiteralPath $d) { Copy-Item -LiteralPath $ctbSrc -Destination (Join-Path $d 'fdv_gray.ctb') -Force; $copied++ } } catch {}
    }
    if ($copied -eq 0) { Log '  출력 스타일 폴더를 못 찾아 회색 채움 스타일을 못 넣었어요' }
    try { Invoke-Com { $modelLayout.RefreshPlotDeviceInfo() } | Out-Null } catch {}
  }
  $wantStyle = 'fdv_gray.ctb'
  try { $cfgFile = Join-Path $Here 'config.json'; if (Test-Path $cfgFile) { $c = Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json; if ($c.plotStyle) { $wantStyle = [string]$c.plotStyle } } } catch {}
  $styleNames = @()
  try { $styleNames = @($modelLayout.GetPlotStyleTableNames()) } catch {}
  $psm = $null; try { $psm = [int]$doc.GetVariable('PSTYLEMODE') } catch {}
  Log ("  출력 스타일 목록 {0}개{1}" -f $styleNames.Count, $(if ($psm -eq 0) { ' (이 도면은 이름 있는 스타일(STB) 방식이라 색 기준 스타일을 못 씀)' } else { '' }))
  function Set-PlotStyle($l) {
    if ($wantStyle -eq 'color') { return }
    $tries = @($wantStyle, 'fdv_gray.ctb', 'grayscale.ctb', 'monochrome.ctb', 'monochrome.stb') | Select-Object -Unique
    foreach ($t in $tries) {
      $hit = $styleNames | Where-Object { $_ -ieq $t } | Select-Object -First 1
      if (-not $hit -and $styleNames.Count -gt 0) { continue }
      if (-not $hit) { $hit = $t }
      try {
        $l.StyleSheet = $hit; $l.PlotWithPlotStyles = $true
        if (-not $script:styleLogged) { $script:styleLogged = $true; Log "  출력 스타일: $hit" }
        return
      } catch {}
    }
    Log '  흑백 출력 스타일을 못 정해서 색 그대로 출력'
  }

  # 도면의 UCS(사용자 좌표계)가 세계 좌표와 다르면 기록하고, 좌표 변환에 쓴다
  try {
    $uo = $doc.GetVariable('UCSORG'); $ux0 = $doc.GetVariable('UCSXDIR')
    Log ("  UCS 원점 {0:0} / {1:0}, X방향 {2:N2},{3:N2} / 세계좌표계={4}" -f [double]$uo[0], [double]$uo[1], [double]$ux0[0], [double]$ux0[1], $doc.GetVariable('WORLDUCS'))
  } catch {}
  # ── 출력 창 좌표 보정 ──
  # 출력 창(SetWindowToPlot)에 넣은 좌표와 실제로 찍히는 곳이 도면마다 어긋날 수 있다(화면 기준점 등).
  # 추측하지 않고 직접 잰다: 다른 레이어를 모두 끄고 도곽 가운데에 시험용 사각형 하나만 그려 PDF로 찍은 뒤,
  # 그 사각형이 종이의 어디에 찍혔는지 읽어서 차이(d)를 구한다. 이후 모든 창 = 도곽 좌표 - d.
  $script:off = $null
  function Read-ViewInfo {
    $tg = @(0.0, 0.0); $vc = @(0.0, 0.0); $tw = 0.0; $dc = $null
    try { $t = $doc.GetVariable('TARGET'); $tg = @([double]$t[0], [double]$t[1]) } catch {}
    try { $t = $doc.GetVariable('VIEWCTR'); $vc = @([double]$t[0], [double]$t[1]) } catch {}
    try { $tw = [double]$doc.GetVariable('VIEWTWIST') } catch {}
    try { $r = $doc.Utility.TranslateCoordinates([double[]]@(0.0, 0.0, 0.0), 0, 2, 0); $dc = @([double]$r[0], [double]$r[1]) } catch {}
    $dcs = if ($dc) { '{0:0} / {1:0}' -f $dc[0], $dc[1] } else { '못 읽음' }
    Log ("  화면 정보: 기준점(TARGET) {0:0} / {1:0}, 화면 가운데(VIEWCTR) {2:0} / {3:0}, 회전 {4:0.###}, 세계 0,0의 화면 좌표 {5}" -f $tg[0], $tg[1], $vc[0], $vc[1], $tw, $dcs)
    return @{ Target = $tg }
  }
  function Convert-ToPlotWin([double]$x, [double]$y) {
    return @(($x - $script:off[0]), ($y - $script:off[1]))
  }
  # 시험용 사각형을 찍어 d를 잰다. 창 가운데 = 사각형 가운데 - d0, 창 크기 = WinW x WinH (용지에 맞춤)
  function Invoke-Probe($l, [double]$cx, [double]$cy, [double]$pw, [double]$ph, [double]$d0x, [double]$d0y, [double]$winW, [double]$winH, [int]$no) {
    $medias = Set-PdfDevice $l
    $m = Select-Media $medias 841 594 $true
    if (-not $m -or $m.Rotate) { Log '  보정: 가로 A1 용지를 못 찾아 건너뜀'; return $null }
    Invoke-Com { $l.CanonicalMediaName = $m.Name } | Out-Null
    Invoke-Com { $l.PlotRotation = 0 } | Out-Null
    Invoke-Com { $l.PaperUnits = 1 } | Out-Null
    $wcx = $cx - $d0x; $wcy = $cy - $d0y
    $ll = [double[]]@(($wcx - $winW / 2), ($wcy - $winH / 2)); $ur = [double[]]@(($wcx + $winW / 2), ($wcy + $winH / 2))
    Invoke-Com { $l.SetWindowToPlot($ll, $ur) } | Out-Null
    Invoke-Com { $l.PlotType = 4 } | Out-Null
    Invoke-Com { $l.UseStandardScale = $true } | Out-Null
    Invoke-Com { $l.StandardScale = 0 } | Out-Null
    Invoke-Com { $l.CenterPlot = $true } | Out-Null
    $pf = Join-Path $tmp ("probe$no.pdf")
    try { Invoke-Com { $doc.Plot.PlotToFile($pf, $device) } 120 | Out-Null } catch { Log "  보정 출력 오류: $_"; return $null }
    if (-not (Test-Path -LiteralPath $pf)) { Log '  보정 출력 파일이 안 생김'; return $null }
    $bb = $null
    try { $bb = [FdvPdf]::PathBBox($pf) } catch { Log "  보정 PDF 읽기 오류: $($_.Exception.Message)"; return $null }
    if ($bb.Count -lt 6) { Log "  보정 ${no}차: 시험 사각형이 종이 밖에 찍힘"; return $null }
    if ($bb[0] -le 0 -or $bb[1] -le 0) {
      # PDF에서 종이 크기를 못 읽으면 고른 용지 크기(mm)로 (가로 방향)
      $msz = Get-MediaSize $m.Name
      if (-not $msz) { Log "  보정 ${no}차: 종이 크기를 몰라서 못 씀"; return $null }
      $bb[0] = [Math]::Max($msz.W, $msz.H) * 72 / 25.4; $bb[1] = [Math]::Min($msz.W, $msz.H) * 72 / 25.4
    }
    $o = Get-ProbeOffset $bb $cx $cy $pw $ph $wcx $wcy
    if ($o) { Log ("  보정 {0}차: 사각형이 종이 {1:0}~{2:0} / {3:0}~{4:0} pt에 찍힘 → 차이 {5:0} / {6:0}" -f $no, $bb[2], $bb[4], $bb[3], $bb[5], $o.DX, $o.DY) }
    else { Log "  보정 ${no}차: 사각형 모양이 이상해서 못 씀" }
    return $o
  }
  function Measure-PlotOffset($l, $f, [double]$extW, [double]$extH) {
    $vi = Read-ViewInfo
    $fw = $f.MaxX - $f.MinX; $fh = $f.MaxY - $f.MinY
    $cx = ($f.MinX + $f.MaxX) / 2; $cy = ($f.MinY + $f.MaxY) / 2
    $pw = $fw * 0.2; $ph = $fh * 0.2
    $layers = @(); $oldActive = $null; $probeLayer = $null; $ent = $null
    $res = $null
    try {
      $oldActive = $doc.ActiveLayer
      $probeLayer = $doc.Layers.Add('FDV_PROBE_' + (Get-Random))
      $probeLayer.LayerOn = $true; try { $probeLayer.Freeze = $false } catch {}; try { $probeLayer.Lock = $false } catch {}
      $doc.ActiveLayer = $probeLayer
      foreach ($ly in $doc.Layers) {
        try { if ($ly.Name -ne $probeLayer.Name -and [bool]$ly.LayerOn) { $ly.LayerOn = $false; $layers += $ly } } catch {}
      }
      $pts = [double[]]@(($cx - $pw / 2), ($cy - $ph / 2), ($cx + $pw / 2), ($cy - $ph / 2), ($cx + $pw / 2), ($cy + $ph / 2), ($cx - $pw / 2), ($cy + $ph / 2))
      $ent = $doc.ModelSpace.AddLightWeightPolyline($pts)
      $ent.Closed = $true; $ent.Layer = $probeLayer.Name; try { $ent.Color = 7 } catch {}
      # 1차: 넓은 창(도면 범위의 3배)으로 대충 찾기. 못 찾으면 화면 기준점을 빼서 한 번 더.
      $big = 3 * [Math]::Max($extW, $extH * 1.414)
      $o1 = Invoke-Probe $l $cx $cy $pw $ph 0 0 $big ($big / 1.414) 1
      if (-not $o1) { $o1 = Invoke-Probe $l $cx $cy $pw $ph $vi.Target[0] $vi.Target[1] ($big * 4) ($big * 4 / 1.414) 2 }
      if ($o1) {
        # 2차: 도곽 크기 창으로 정밀하게
        $o2 = Invoke-Probe $l $cx $cy $pw $ph $o1.DX $o1.DY $fw $fh 3
        if ($o2) {
          # 3차: 보정한 값으로 찍으면 사각형이 종이 한가운데 와야 한다. 확인될 때만 보정값을 쓴다.
          $o3 = Invoke-Probe $l $cx $cy $pw $ph $o2.DX $o2.DY $fw $fh 4
          if ($o3) {
            $err = [Math]::Max([Math]::Abs($o3.DX - $o2.DX) / $fw, [Math]::Abs($o3.DY - $o2.DY) / $fh) * 100
            Log ("  보정 확인: 남은 어긋남 {0:0.00}% (도곽 크기 대비)" -f $err)
            if ($err -lt 1.0) { $res = @($o2.DX, $o2.DY) }
            else { Log '  보정 확인 실패(어긋남이 1% 넘음)' }
          } else { Log '  보정 확인 실패(확인용 출력에서 사각형이 안 보임)' }
        }
      }
    } catch { Log "  보정 중 오류: $($_.Exception.Message)" }
    finally {
      try { if ($ent) { $ent.Delete() } } catch {}
      foreach ($ly in $layers) { try { $ly.LayerOn = $true } catch {} }
      try { if ($oldActive) { $doc.ActiveLayer = $oldActive } } catch {}
      try { if ($probeLayer) { $probeLayer.Delete() } } catch {}
    }
    if ($res) { Log ("  출력 창 보정값: {0:0} / {1:0}" -f $res[0], $res[1]); return $res }
    Log ("  보정을 못 해서 화면 기준점(TARGET)으로 대신: {0:0} / {1:0}" -f $vi.Target[0], $vi.Target[1])
    return $vi.Target
  }

  function Set-PdfDevice($l) {
    Invoke-Com { $l.ConfigName = $device } | Out-Null
    Invoke-Com { $l.RefreshPlotDeviceInfo() } | Out-Null
    Set-PlotStyle $l
    return @(Invoke-Com { $l.GetCanonicalMediaNames() })
  }

  # 범위 전체를 A1에 맞춰 (마지막 수단)
  function Set-ExtentsFit($l, [bool]$landscape) {
    $medias = Set-PdfDevice $l
    $m = Select-Media $medias 841 594 $landscape
    if ($m) { Invoke-Com { $l.CanonicalMediaName = $m.Name } | Out-Null; Invoke-Com { $l.PlotRotation = $(if ($m.Rotate) { 1 } else { 0 }) } | Out-Null }
    Invoke-Com { $l.PlotType = 1 } | Out-Null          # 범위(Extents)
    Invoke-Com { $l.UseStandardScale = $true } | Out-Null
    Invoke-Com { $l.StandardScale = 0 } | Out-Null     # 용지에 맞춤
    Invoke-Com { $l.CenterPlot = $true } | Out-Null
  }

  $pages = @()   # @{ Label; Prepare = scriptblock; Layout }

  # 1) 배치 탭
  $paper = @()
  foreach ($l in @(Invoke-Com { $doc.Layouts })) {
    if ([bool]$l.ModelType) { continue }
    $has = $false
    try { foreach ($e in $l.Block) { if ($e.ObjectName -ne 'AcDbViewport') { $has = $true; break } } } catch {}
    if ($has) { $paper += $l }
  }
  $paper = @($paper | Sort-Object { [int]$_.TabOrder })
  if ($paper.Count -gt 0) {
    Log "  배치 탭 $($paper.Count)개로 출력"
    foreach ($l in $paper) {
      $pages += @{ Label = [string]$l.Name; Layout = $l; Kind = 'layout' }
    }
  } else {
    # 2) 모델의 도곽 찾기 (실패해도 모델 전체 한 장으로 넘어간다)
    Log '  모델에서 도곽 찾는 중'
    $frames = @(); $extW = 1; $extH = 1
    try {
      $cands = New-Object 'System.Collections.Generic.List[object]'
      $missingArg = [Reflection.Missing]::Value
      try {
        $emin = $doc.GetVariable('EXTMIN'); $emax = $doc.GetVariable('EXTMAX')
        $extW = [double]$emax[0] - [double]$emin[0]; $extH = [double]$emax[1] - [double]$emin[1]
      } catch {}
      if ($extW -le 0 -or $extH -le 0 -or $extW -gt 1e12) { $extW = 1; $extH = 1 }
      # 도곽은 도면 범위의 5%보다 작을 수 없다 (작은 블록은 범위를 계산하지 않는다 → 빠름)
      $thr = 0.05 * [Math]::Max($extW, $extH)
      if ($extW -le 1) { $thr = 0 }
      $sw = [Diagnostics.Stopwatch]::StartNew()

      # ── 1) 블록: 이름별로 한 번만 크기를 재고, 도곽이 될 수 있는 크기인 것만 범위를 계산 ──
      function Get-Sel([int16[]]$codes, [object[]]$vals) {
        Set-Step '도곽 후보 고르기'
        $ss = $doc.SelectionSets.Add('FDV' + (Get-Random))
        try { $ss.Select(5, $missingArg, $missingArg, $codes, $vals) } catch { Set-Step ''; try { $ss.Delete() } catch {}; throw }
        Set-Step ''
        return ,$ss
      }
      Wait-ZwIdle '도곽 찾기 전' 20
      function Add-InsertCand($e, [string]$bn) {
        $mn = $null; $mx = $null
        $e.GetBoundingBox([ref]$mn, [ref]$mx)
        $cands.Add([pscustomobject]@{ Kind = 'block'; Name = $bn; MinX = [double]$mn[0]; MinY = [double]$mn[1]; MaxX = [double]$mx[0]; MaxY = [double]$mx[1] })
      }
      # 빠른 길: ZWCAD 안에서 리습으로 모델의 블록마다 이름·범위를 한꺼번에 파일로 뽑는다
      # (블록 이름마다 COM으로 선택·범위 계산을 하면 큰 도면은 30초 넘게 걸림)
      $fastIns = $null
      try {
        $t0f = Get-Date
        $bf = Join-Path $env:PUBLIC ('fdv_ins_' + [guid]::NewGuid().ToString('N') + '.txt')
        $lispB = '(progn (vl-load-com) (setq fdvf (open "' + ($bf -replace '\\', '/') + '" "w") fdvs (ssget "X" (list (cons 0 "INSERT") (cons 410 "Model"))) fdvi 0)' +
          '(if fdvs (repeat (sslength fdvs) (setq fdve (ssname fdvs fdvi) fdvi (1+ fdvi) fdvn (cdr (assoc 2 (entget fdve))))' +
          '(if (and (/= (substr fdvn 1 1) "*") (not (vl-catch-all-error-p (vl-catch-all-apply (function vla-getboundingbox) (list (vlax-ename->vla-object fdve) (quote fdvmn) (quote fdvmx))))))' +
          '(progn (setq fdvmn (vlax-safearray->list fdvmn) fdvmx (vlax-safearray->list fdvmx))' +
          '(write-line (strcat fdvn "\t" (rtos (car fdvmn) 2 4) "\t" (rtos (cadr fdvmn) 2 4) "\t" (rtos (car fdvmx) 2 4) "\t" (rtos (cadr fdvmx) 2 4)) fdvf)))))' +
          '(write-line "<<FDV-END>>" fdvf) (close fdvf) (setq fdvf nil fdvs nil fdve nil fdvmn nil fdvmx nil) (princ))' + "`n"
        Invoke-Com { $doc.SendCommand($lispB) } 30 | Out-Null
        $until = (Get-Date).AddSeconds(60); $bytes = $null
        while ((Get-Date) -lt $until) {
          if (Test-Path -LiteralPath $bf) {
            try { $bytes = [IO.File]::ReadAllBytes($bf) } catch { $bytes = $null }
            if ($bytes -and [Text.Encoding]::ASCII.GetString($bytes).Contains('<<FDV-END>>')) { break }
          }
          Start-Sleep -Milliseconds 200
        }
        Remove-Item -LiteralPath $bf -Force -ErrorAction SilentlyContinue
        if (-not $bytes -or -not [Text.Encoding]::ASCII.GetString($bytes).Contains('<<FDV-END>>')) { throw '리습 결과 파일이 안 생김' }
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $fastIns = New-Object 'System.Collections.Generic.List[object]'
        foreach ($ln in (([Text.Encoding]::Default.GetString($bytes)) -split "`r?`n")) {
          if (-not $ln -or $ln -eq '<<FDV-END>>') { continue }
          $pp = $ln -split "`t"
          if ($pp.Count -ne 5) { continue }
          $fastIns.Add([pscustomobject]@{ Kind = 'block'; Name = $pp[0]; MinX = [double]::Parse($pp[1], $inv); MinY = [double]::Parse($pp[2], $inv); MaxX = [double]::Parse($pp[3], $inv); MaxY = [double]::Parse($pp[4], $inv) })
        }
        Log ("  블록 {0}개 범위를 한 번에 읽음 ({1:0.0}초)" -f $fastIns.Count, ((Get-Date) - $t0f).TotalSeconds)
      } catch { Log "  빠른 블록 범위 읽기 실패, 하나씩 계산: $($_.Exception.Message)"; $fastIns = $null }

      if ($fastIns) {
        # 1단계와 같게: 이름마다 첫 번째 것은 크기와 상관없이 후보 (범위 다시 잡기에 씀)
        $seen = @{}; $rest = New-Object 'System.Collections.Generic.List[object]'
        foreach ($c in $fastIns) { if ($seen.ContainsKey($c.Name)) { $rest.Add($c) } else { $seen[$c.Name] = $true; $cands.Add($c) } }
        $r = Get-RobustExtents $cands.ToArray() $extW $extH
        if ($r.Changed) {
          Log ("  도면 범위 {0:N0} x {1:N0}이(가) 멀리 떨어진 개체 때문에 너무 커서, 블록 위치로 다시 잡음: {2:N0} x {3:N0} (빼낸 개체 {4}개)" -f $extW, $extH, $r.W, $r.H, $r.Outliers.Count)
          foreach ($o in $r.Outliers) { [void]$cands.Remove($o) }
          $extW = $r.W; $extH = $r.H
          $thr = 0.05 * [Math]::Max($extW, $extH)
        }
        # 2단계와 같게: 나머지는 도곽이 될 수 있는 크기만
        $nSkip = 0
        foreach ($c in $rest) { if ([Math]::Max($c.MaxX - $c.MinX, $c.MaxY - $c.MinY) -ge $thr) { $cands.Add($c) } else { $nSkip++ } }
        Log ("  블록 {0}개 중 {1}개가 도곽 후보 크기 (작아서 건너뜀 {2}개, {3:0.0}초)" -f $fastIns.Count, $cands.Count, $nSkip, $sw.Elapsed.TotalSeconds)
      } else {
        if (-not $blocks) { $t0b = Get-Date; $blocks = @(Invoke-Com { $doc.Blocks }); Log ("  블록 목록 $($blocks.Count)개 ({0:N1}초)" -f ((Get-Date) - $t0b).TotalSeconds) }
        $names = New-Object 'System.Collections.Generic.List[string]'
        foreach ($b in $blocks) {
          try {
            $bn = [string]$b.Name
            if ($bn.StartsWith('*')) { continue }
            if ([bool]$b.IsLayout) { continue }
            $names.Add($bn)
          } catch {}
        }
        Log "  블록 종류 $($names.Count)개 확인 중"
        $nIns = 0; $nBox = 0; $nSkip = 0
        # 1단계: 이름마다 첫 번째 것만 범위를 잰다 (블록 자체 크기 알아내기)
        $multi = New-Object 'System.Collections.Generic.List[object]'
        foreach ($bn in $names) {
          $ss = $null
          try {
            $ss = Get-Sel ([int16[]]@(0, 410, 2)) ([object[]]@('INSERT', 'Model', (Get-WildcardEscaped $bn)))
            $cnt = [int]$ss.Count
            if ($cnt -eq 0) { continue }
            $nIns += $cnt
            $e0 = $ss.Item(0)
            $mn = $null; $mx = $null
            $e0.GetBoundingBox([ref]$mn, [ref]$mx)
            $sc = [Math]::Max([Math]::Abs([double]$e0.XScaleFactor), [Math]::Abs([double]$e0.YScaleFactor))
            if ($sc -le 0) { $sc = 1 }
            $defL = [Math]::Max([double]$mx[0] - [double]$mn[0], [double]$mx[1] - [double]$mn[1]) / $sc
            $cands.Add([pscustomobject]@{ Kind = 'block'; Name = $bn; MinX = [double]$mn[0]; MinY = [double]$mn[1]; MaxX = [double]$mx[0]; MaxY = [double]$mx[1] }); $nBox++
            if ($cnt -gt 1) { $multi.Add(@{ Name = $bn; Cnt = $cnt; DefL = $defL }) }
          } catch {
          } finally { if ($ss) { try { $ss.Delete() } catch {} } }
        }
        # 도면 범위(EXTMIN/EXTMAX)가 멀리 떨어진 개체 하나 때문에 엄청 커지는 도면이 있다.
        # 그러면 '도곽은 범위의 5% 이상' 기준이 틀어져 진짜 도곽을 건너뛰므로, 블록들로 범위를 다시 잡는다.
        $r = Get-RobustExtents $cands.ToArray() $extW $extH
        if ($r.Changed) {
          Log ("  도면 범위 {0:N0} x {1:N0}이(가) 멀리 떨어진 개체 때문에 너무 커서, 블록 위치로 다시 잡음: {2:N0} x {3:N0} (빼낸 개체 {4}개)" -f $extW, $extH, $r.W, $r.H, $r.Outliers.Count)
          foreach ($o in $r.Outliers) { [void]$cands.Remove($o) }
          $extW = $r.W; $extH = $r.H
          $thr = 0.05 * [Math]::Max($extW, $extH)
        }
        # 2단계: 여러 번 넣은 블록은 도곽 크기가 될 수 있는 것만 범위를 잰다
        foreach ($m in $multi) {
          $bn = $m.Name; $cnt = $m.Cnt
          $need = if ($m.DefL -gt 0) { $thr / $m.DefL } else { 0 }
          $ss = $null
          try {
            if ($need -le 1.0001) {
              $ss = Get-Sel ([int16[]]@(0, 410, 2)) ([object[]]@('INSERT', 'Model', (Get-WildcardEscaped $bn)))
              for ($i = 1; $i -lt [int]$ss.Count; $i++) { try { Add-InsertCand $ss.Item($i) $bn; $nBox++ } catch {} }
            } else {
              try {
                $ss = Get-Sel ([int16[]]@(0, 410, 2, -4, -4, 41, -4, 41, -4)) ([object[]]@('INSERT', 'Model', (Get-WildcardEscaped $bn), '<OR', '>=', [double]$need, '<=', [double](-$need), 'OR>'))
                $c2 = [int]$ss.Count
                # 첫 번째 것은 1단계에서 이미 쟀다: 같은 자리 후보는 나중에 하나로 합쳐진다
                for ($i = 0; $i -lt $c2; $i++) { try { Add-InsertCand $ss.Item($i) $bn; $nBox++ } catch {} }
                $nSkip += [Math]::Max(0, $cnt - 1 - $c2)
              } catch {
                if ($ss) { try { $ss.Delete() } catch {}; $ss = $null }
                $ss = Get-Sel ([int16[]]@(0, 410, 2)) ([object[]]@('INSERT', 'Model', (Get-WildcardEscaped $bn)))
                for ($i = 1; $i -lt [int]$ss.Count; $i++) {
                  try { $e = $ss.Item($i); if ([Math]::Abs([double]$e.XScaleFactor) -ge $need -or [Math]::Abs([double]$e.YScaleFactor) -ge $need) { Add-InsertCand $e $bn; $nBox++ } else { $nSkip++ } } catch {}
                }
              }
            }
          } catch {
          } finally { if ($ss) { try { $ss.Delete() } catch {} } }
        }
        Log ("  블록 {0}개 중 {1}개만 범위 계산 (작아서 건너뜀 {2}개, {3:0.0}초)" -f $nIns, $nBox, $nSkip, $sw.Elapsed.TotalSeconds)
      }

      # 블록에서 표준 용지 크기 도곽을 찾았으면, 닫힌 사각형만 가볍게 본다 (테두리만 그린 장이 섞여 있을 수 있어서).
      # 사각형이 아주 많으면 건너뛰고, 폴리선 전체 확인은 하지 않는다.
      $blockFrames = @(Select-Frames $cands.ToArray() $extW $extH)
      $skipRects = ($blockFrames.Count -gt 0 -and [FdvFrames]::LastExact)
      if ($skipRects) { Log "  블록에서 표준 크기 도곽 $($blockFrames.Count)장을 찾음 (닫힌 사각형만 더 확인)" }

      # ── 2) 사각형 폴리선 ──
      $passes = @(
        @{ Name = '사각형'; Codes = [int16[]]@(0, 410, -4, 90, 90, -4); Values = [object[]]@('LWPOLYLINE', 'Model', '<OR', [int]4, [int]5, 'OR>') },
        @{ Name = '폴리선'; Codes = [int16[]]@(0, 410); Values = [object[]]@('LWPOLYLINE', 'Model'); OnlyIfEmpty = '사각형' }
      )
      $passCounts = @{}
      foreach ($pass in $passes) {
        if ($skipRects -and $pass.OnlyIfEmpty) { break }
        # '사각형' 필터가 안 먹는 ZWCAD 버전이면 폴리선 전체를 직접 본다
        if ($pass.OnlyIfEmpty -and $passCounts[$pass.OnlyIfEmpty] -gt 0) { continue }
        $before = $cands.Count
        $ss = $null; $total = 0
        $sw.Restart()
        try {
          $ss = Get-Sel $pass.Codes $pass.Values
          $total = [int]$ss.Count
          if ($skipRects -and $total -gt 2000) { Log "  사각형이 ${total}개로 많아 건너뜀 (블록 도곽만 씀)"; $total = 0; continue }
          Log "  $($pass.Name) 후보 ${total}개 확인 중"
          for ($i = 0; $i -lt $total; $i++) {
            if ($i -gt 0 -and $i % 1000 -eq 0) { Log "  $($pass.Name) 확인 $i/$total" }
            try {
              $co = [double[]]$ss.Item($i).Coordinates
              if ($co.Count -eq 10 -and [Math]::Abs($co[0] - $co[8]) -lt 1e-6 -and [Math]::Abs($co[1] - $co[9]) -lt 1e-6) { $co = $co[0..7] }
              elseif ($co.Count -ne 8) { continue }
              if (Test-RectCoords $co) {
                $xs = @($co[0], $co[2], $co[4], $co[6]); $ys = @($co[1], $co[3], $co[5], $co[7])
                $mnx = ($xs | Measure-Object -Minimum).Minimum; $mxx = ($xs | Measure-Object -Maximum).Maximum
                $mny = ($ys | Measure-Object -Minimum).Minimum; $mxy = ($ys | Measure-Object -Maximum).Maximum
                if ([Math]::Max($mxx - $mnx, $mxy - $mny) -lt $thr) { continue }
                $cands.Add([pscustomobject]@{ Kind = 'rect'; Name = ''; MinX = $mnx; MaxX = $mxx; MinY = $mny; MaxY = $mxy })
              }
            } catch {}
          }
        } catch {
          Log "  $($pass.Name) 찾기 실패(건너뜀): $($_.Exception.Message)"
        } finally {
          if ($ss) { try { $ss.Delete() } catch {} }
        }
        $passCounts[$pass.Name] = $total
        Log ("  {0}에서 도곽 후보 {1}개 ({2:0.0}초)" -f $pass.Name, ($cands.Count - $before), $sw.Elapsed.TotalSeconds)
      }
      # 기록용: 자주 나오는 크기
      $sizes = @($cands | Group-Object { '{0:N0} x {1:N0}' -f ($_.MaxX - $_.MinX), ($_.MaxY - $_.MinY) } | Sort-Object Count -Descending | Select-Object -First 5 | ForEach-Object { "$($_.Name) ($($_.Count))" })
      Log ('  후보 크기: ' + ($sizes -join ', ') + ('  / 도면 범위 {0:N0} x {1:N0}' -f $extW, $extH))
      $frames = @(Select-Frames $cands.ToArray() $extW $extH)
      Log "  도곽 후보 $($cands.Count)개 중 도곽 $($frames.Count)장"
      $fi = 0
      foreach ($f in $frames) { $fi++; Log ("    도곽 {0}: {1} {2} / {3:0} / {4:0}  ~  {5:0} / {6:0}" -f $fi, $f.Kind, $f.Name, $f.MinX, $f.MinY, $f.MaxX, $f.MaxY) }
    } catch {
      Log "  도곽 찾기 실패, 모델 전체로 출력: $($_.Exception.Message)"
      $frames = @()
    }
    if ($frames.Count -gt 0) {
      $i = 0
      foreach ($f in $frames) { $i++; $pages += @{ Label = ('{0:D2}' -f $i); Layout = $modelLayout; Kind = 'frame'; Frame = $f } }
    } else {
      Log '  도곽을 못 찾아 모델 전체를 한 장으로'
      $pages += @{ Label = '전체'; Layout = $modelLayout; Kind = 'whole'; Landscape = ($extW -ge $extH) }
    }
  }

  # ── 페이지마다 출력 ──
  # 도곽 중 표준 크기(용지 x 축척)인 것의 용지: 표준 크기가 아닌 장도 이 용지로 맞춘다
  $docPaper = $null
  foreach ($pg in $pages) { if ($pg.Kind -eq 'frame') { $f0 = $pg.Frame; $docPaper = Find-PaperScale ($f0.MaxX - $f0.MinX) ($f0.MaxY - $f0.MinY); if ($docPaper) { break } } }
  $parts = @()
  $blankCount = 0
  $k = 0
  foreach ($pg in $pages) {
    $k++
    $l = $pg.Layout
    $part = Join-Path $tmp ('p{0:D3}.pdf' -f $k)
    Invoke-Com { $doc.ActiveLayout = $l } | Out-Null
    try {
    switch ($pg.Kind) {
      'layout' {
        $origMedia = [string](Invoke-Com { $l.CanonicalMediaName })
        $origRot = [int](Invoke-Com { $l.PlotRotation })
        $sz = Get-MediaSize $origMedia
        $medias = Set-PdfDevice $l
        $m = $null
        if ($sz) { $m = Select-Media $medias ([Math]::Max($sz.W, $sz.H)) ([Math]::Min($sz.W, $sz.H)) ($sz.W -ge $sz.H) }
        if ($m) {
          Invoke-Com { $l.CanonicalMediaName = $m.Name } | Out-Null
          Invoke-Com { $l.PlotRotation = $(if ($m.Rotate) { ($origRot + 1) % 4 } else { $origRot }) } | Out-Null
        } else {
          Log "  [$($pg.Label)] 용지($origMedia)를 PDF 장치에서 못 찾아 범위에 맞춰 출력"
          Set-ExtentsFit $l $true
        }
      }
      'frame' {
        $f = $pg.Frame
        $w = $f.MaxX - $f.MinX; $h = $f.MaxY - $f.MinY; $land = ($w -ge $h)
        # 창 좌표는 화면 좌표(DCS) 기준이라, 도곽 좌표(세계)를 바꿔 넣는다.
        # 보정(시험 출력)은 용지를 A1로 바꿔 놓으므로, 용지를 고르기 "전"에 먼저 한다.
        # (예전에는 고른 뒤에 해서 첫 장만 A1로 찍혀 다른 장과 크기가 달랐음)
        if (-not $script:off) { $script:off = Measure-PlotOffset $l $f $extW $extH }
        $medias = Set-PdfDevice $l
        $ps = Find-PaperScale $w $h
        $m = $null
        if ($ps) { $m = Select-Media $medias $ps.L $ps.S $land }
        if (-not $m) {
          $ps = $null
          # 표준 크기가 아닌 장은 같은 도면의 표준 도곽과 같은 용지에 맞춰 (페이지마다 종이 크기가 같게), 없으면 A1
          if ($docPaper) { $m = Select-Media $medias $docPaper.L $docPaper.S $land }
          if (-not $m) { $m = Select-Media $medias 841 594 $land }
        }
        if ($m) { Invoke-Com { $l.CanonicalMediaName = $m.Name } | Out-Null; Invoke-Com { $l.PlotRotation = $(if ($m.Rotate) { 1 } else { 0 }) } | Out-Null }
        Invoke-Com { $l.PaperUnits = 1 } | Out-Null   # mm
        $w1 = Convert-ToPlotWin $f.MinX $f.MinY; $w2 = Convert-ToPlotWin $f.MaxX $f.MaxY
        $w3 = Convert-ToPlotWin $f.MinX $f.MaxY; $w4 = Convert-ToPlotWin $f.MaxX $f.MinY
        $ux = @($w1[0], $w2[0], $w3[0], $w4[0]); $uy = @($w1[1], $w2[1], $w3[1], $w4[1])
        $ll = [double[]]@(($ux | Measure-Object -Minimum).Minimum, ($uy | Measure-Object -Minimum).Minimum)
        $ur = [double[]]@(($ux | Measure-Object -Maximum).Maximum, ($uy | Measure-Object -Maximum).Maximum)
        Invoke-Com { $l.SetWindowToPlot($ll, $ur) } | Out-Null
        Log ("  [$($pg.Label)] 출력 창(화면 좌표) {0:0} / {1:0}  ~  {2:0} / {3:0}" -f $ll[0], $ll[1], $ur[0], $ur[1])
        Invoke-Com { $l.PlotType = 4 } | Out-Null     # 창(Window)
        if ($ps) {
          Invoke-Com { $l.UseStandardScale = $false } | Out-Null
          Invoke-Com { $l.SetCustomScale([double]1, [double]$ps.N) } | Out-Null
          Log "  [$($pg.Label)] $($ps.Paper) 1/$($ps.N)"
        } else {
          Invoke-Com { $l.UseStandardScale = $true } | Out-Null
          Invoke-Com { $l.StandardScale = 0 } | Out-Null
          Log "  [$($pg.Label)] 용지에 맞춤"
        }
        Invoke-Com { $l.CenterPlot = $true } | Out-Null
      }
      'whole' { Set-ExtentsFit $l $pg.Landscape }
    }
    } catch { Log "  [$($pg.Label)] 출력 설정 오류(건너뜀): $($_.Exception.Message)"; continue }
    Log "  [$($pg.Label)] 출력 중 ($k/$($pages.Count))"
    try {
      Invoke-Com { $doc.Plot.PlotToFile($part, $device) } 300 | Out-Null
    } catch { Log "  [$($pg.Label)] 출력 오류: $_" }
    if (-not (Test-Path -LiteralPath $part) -and $pg.Kind -eq 'layout') {
      Log "  [$($pg.Label)] 범위에 맞춰 다시 출력"
      Set-ExtentsFit $l $true
      try { Invoke-Com { $doc.Plot.PlotToFile($part, $device) } 300 | Out-Null } catch { Log "  다시 출력 오류: $_" }
    }
    if (Test-Path -LiteralPath $part) {
      # 빈 종이인지 확인 (선이 하나도 없으면 출력 위치가 틀린 것)
      $blank = $false
      try { $blank = (([FdvPdf]::PathBBox($part)).Count -lt 6) } catch {}
      if ($blank) { $blankCount++; Log "  [$($pg.Label)] 빈 종이로 나옴" }
      $parts += @{ Path = $part; Label = $pg.Label; Blank = $blank }
    }
  }
  if ($parts.Count -gt 0 -and $blankCount -eq $parts.Count -and $pages[0].Kind -eq 'frame') {
    Log "  도곽 ${blankCount}장이 모두 빈 종이라 버리고 모델 전체를 한 장으로 다시 출력"
    $parts = @()
  }
  if ($parts.Count -eq 0 -and $pages.Count -gt 0 -and $pages[0].Kind -eq 'frame') {
    Log '  도곽별 출력이 안 돼서 모델 전체를 한 장으로 다시 출력'
    $part = Join-Path $tmp 'whole.pdf'
    try {
      Invoke-Com { $doc.ActiveLayout = $modelLayout } | Out-Null
      Set-ExtentsFit $modelLayout ($extW -ge $extH)
      Invoke-Com { $doc.Plot.PlotToFile($part, $device) } 300 | Out-Null
    } catch { Log "  전체 출력 오류: $_" }
    if (Test-Path -LiteralPath $part) { $parts += @{ Path = $part; Label = '전체' } }
  }
  if ($parts.Count -eq 0) { throw 'ZWCAD가 PDF를 만들지 못했어요. 이 PC에서 도면을 열어 PDF 출력이 되는지 확인해 주세요.' }

  # ── 합치기 / 저장 ──
  $outs = @()
  $qpdf = Join-Path $Here 'qpdf\qpdf.exe'
  if (-not (Test-Path -LiteralPath $qpdf)) { $qpdf = Join-Path $env:LOCALAPPDATA 'FieldDocConverter\qpdf\qpdf.exe' }
  if ($parts.Count -eq 1) {
    Copy-Item -LiteralPath $parts[0].Path -Destination $OutPdf -Force
    $outs += $OutPdf
  } elseif (Test-Path -LiteralPath $qpdf) {
    $merged = Join-Path $tmp 'merged.pdf'
    $qargs = @('--empty', '--pages') + @($parts | ForEach-Object { $_.Path }) + @('--', $merged)
    & $qpdf @qargs
    if (-not (Test-Path -LiteralPath $merged)) { throw "PDF 합치기 실패 (qpdf 코드 $LASTEXITCODE)" }
    Copy-Item -LiteralPath $merged -Destination $OutPdf -Force
    $outs += $OutPdf
  } else {
    $outDir = Split-Path -Parent $OutPdf
    $outBase = [IO.Path]::GetFileNameWithoutExtension($OutPdf)
    foreach ($p in $parts) {
      $dest = Join-Path $outDir ($outBase + ' - ' + (Get-SafeName $p.Label) + '.pdf')
      Copy-Item -LiteralPath $p.Path -Destination $dest -Force
      $outs += $dest
    }
  }
  $result.pages = $parts.Count
  $result.pdfs = @($outs | ForEach-Object { if ($NasRoot) { ConvertTo-DavPath $NasRoot $_ } else { $_ } })
  $result.status = 'ok'
  $msg = "$($parts.Count)페이지 PDF를 만들었어요."
  if ($result.fontsReplaced) { $msg += ' 이 PC에 없는 글꼴(' + ($result.fontsReplaced -join ', ') + ')이 있어서 글꼴을 맑은 고딕으로 바꿔 만들었어요.' }
  if ($result.missingXrefs.Count -gt 0) { $msg += ' 외부참조 ' + ($result.missingXrefs -join ', ') + '를 못 찾아서 그 부분은 빠졌어요.' }
  $result.message = $msg
  Log "  완료: $($outs -join ', ') ($($parts.Count)페이지)"
} catch {
  $result.status = 'error'
  $result.message = [string]$_.Exception.Message
  Log "  실패: $($_.Exception.Message)"
} finally {
  try { New-Item -ItemType File -Path (Join-Path $tmp 'stop.flag') -Force | Out-Null } catch {}
  if ($doc) { try { Invoke-Com { $doc.Close($false) } 30 | Out-Null } catch {} }
  if ($zw -and $created) {
    # 다음 변환이 빠르도록 새로 켠 ZWCAD는 끄지 않고 최소화해서 둔다 (config.json의 keepZwcad=false면 끔)
    $keepZw = $true
    try { $cfgFile = Join-Path $Here 'config.json'; if (Test-Path $cfgFile) { $c = Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json; if ($c.keepZwcad -eq $false) { $keepZw = $false } } } catch {}
    if ($keepZw) {
      try { Invoke-Com { $zw.Visible = $true } 30 | Out-Null; Invoke-Com { $zw.WindowState = 2 } 30 | Out-Null } catch {}
      Log '  ZWCAD는 다음 변환을 위해 켜 둠 (최소화)'
    } else { try { Invoke-Com { $zw.Quit() } 30 | Out-Null } catch {} }
  }
  if ($zw) { try { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($zw) } catch {} }
  Start-Sleep -Milliseconds 500
  if ($watcherProc -and -not $watcherProc.HasExited) { try { $watcherProc.Kill() } catch {} }
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
  $result.finished = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ssK')
  if ($ResultFile) { try { Write-Json $ResultFile $result } catch { Log "결과 파일 쓰기 실패: $_" } }
}
if ($result.status -ne 'ok') { exit 1 }
