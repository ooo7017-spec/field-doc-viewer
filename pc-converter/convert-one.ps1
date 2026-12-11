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
  $ids = Get-ZwProgIds
  foreach ($id in $ids) { try { $zw = [Runtime.InteropServices.Marshal]::GetActiveObject($id); break } catch {} }
  if (-not $zw) {
    foreach ($id in $ids) { try { $zw = New-Object -ComObject $id; $created = $true; break } catch { $lastErr = $_ } }
  }
  if (-not $zw) { throw "ZWCAD를 실행하지 못했어요. 이 PC에 ZWCAD가 설치되어 있는지 확인해 주세요. ($lastErr)" }
  Log ("ZWCAD 연결 (" + $(if ($created) { '새로 실행' } else { '이미 실행 중' }) + ")")

  # 도면을 열 때 뜨는 확인 창(글꼴 없음 등)을 자동으로 닫아 주는 감시를 따로 켠다
  $zwPids = @(Get-Process -Name 'ZWCAD*' -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
  $stopFlag = Join-Path $tmp 'stop.flag'
  if ($zwPids.Count -gt 0) {
    $watchArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + (Join-Path $Here 'dialog-watch.ps1') + '"'),
      '-Pids', ($zwPids -join ','), '-LogFile', ('"' + $LogFile + '"'), '-StopFlag', ('"' + $stopFlag + '"'))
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
  Start-Sleep -Seconds 3
  try { Log '  진행 중인 명령 취소'; Invoke-Com { $doc.SendCommand([string][char]3 + [char]3) } 30 | Out-Null; Start-Sleep -Seconds 1 } catch { Log "  명령 취소 실패(무시): $_" }
  Invoke-Com { $doc.SetVariable('BACKGROUNDPLOT', 0) } | Out-Null

  # ── 외부참조: 경로가 다른 PC 기준이면 이름으로 찾아 다시 연결 ──
  $stopAt = [IO.Path]::GetPathRoot($Dwg)
  if ($NasRoot -and $Dwg.StartsWith($NasRoot, [StringComparison]::OrdinalIgnoreCase)) {
    $share = ($Dwg.Substring($NasRoot.TrimEnd('\').Length).TrimStart('\') -split '\\')[0]
    $stopAt = $NasRoot.TrimEnd('\') + '\' + $share
  }
  $missing = @()
  Log '  외부참조 확인 중'
  $blocks = @(Invoke-Com { $doc.Blocks })
  Log "  블록 $($blocks.Count)개"
  $bi = 0
  foreach ($b in $blocks) {
    $bi++
    $bn = ''; try { $bn = [string]$b.Name } catch {}
    if ($bi % 25 -eq 1) { Log "  블록 확인 $bi/$($blocks.Count) ($bn)" }
    if ($bn.StartsWith('*')) { continue }   # 모델·배치·이름 없는 블록은 외부참조가 아님
    $isX = $false; try { $isX = [bool]$b.IsXRef } catch {}
    if (-not $isX) { continue }
    $xp = ''; try { $xp = [string]$b.Path } catch {}
    Log "  외부참조: $xp"
    $found = Find-XrefFile $xp $dwgDir $stopAt
    if (-not $found) { $missing += (Split-Path -Leaf $xp); Log "  외부참조 못 찾음: $xp"; continue }
    $asWritten = $xp
    if (-not [IO.Path]::IsPathRooted($xp)) { $asWritten = Join-Path $dwgDir $xp }
    $sameFile = $false
    try { $sameFile = ((Resolve-Path -LiteralPath $asWritten -ErrorAction Stop).ProviderPath -eq $found) } catch {}
    if (-not $sameFile) {
      try { Invoke-Com { $b.Path = $found } | Out-Null; Invoke-Com { $b.Reload() } | Out-Null; Log "  외부참조 다시 연결: $xp → $found" }
      catch { Log "  외부참조 다시 연결 실패: $xp ($_)" }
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
      $ss = $doc.SelectionSets.Add('FDVH' + (Get-Random))
      $codes = [int16[]]@(-4, -4, 0, 2, -4, 0, -4)
      $vals = [object[]]@('<OR', '<AND', 'HATCH', 'SOLID', 'AND>', 'SOLID', 'OR>')
      $ss.Select(5, $missingArg, $missingArg, $codes, $vals)
      $cnt = [int]$ss.Count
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
    finally { if ($ss) { try { $ss.Delete() } catch {} } }
    # 블록 안 채움까지 바꾸는 건 오래 걸려서 설정(hatchInBlocks)을 켰을 때만
    $inBlocks = $false
    try { if ($c -and $c.hatchInBlocks) { $inBlocks = $true } } catch {}
    $seen = 0
    if ($inBlocks) {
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
  $wantStyle = 'grayscale.ctb'
  try { $cfgFile = Join-Path $Here 'config.json'; if (Test-Path $cfgFile) { $c = Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json; if ($c.plotStyle) { $wantStyle = [string]$c.plotStyle } } } catch {}
  $styleNames = @()
  try { $styleNames = @($modelLayout.GetPlotStyleTableNames()) } catch {}
  function Set-PlotStyle($l) {
    if ($wantStyle -eq 'color') { return }
    $tries = @($wantStyle, 'monochrome.ctb', 'monochrome.stb')
    foreach ($t in $tries) {
      $hit = $styleNames | Where-Object { $_ -ieq $t } | Select-Object -First 1
      if (-not $hit -and $styleNames.Count -gt 0) { continue }
      if (-not $hit) { $hit = $t }
      try { $l.StyleSheet = $hit; $l.PlotWithPlotStyles = $true; return } catch {}
    }
    Log '  흑백 출력 스타일을 못 정해서 색 그대로 출력'
  }

  # 도면의 UCS(사용자 좌표계)가 세계 좌표와 다르면 기록하고, 좌표 변환에 쓴다
  try {
    $uo = $doc.GetVariable('UCSORG'); $ux0 = $doc.GetVariable('UCSXDIR')
    Log ("  UCS 원점 {0:0} / {1:0}, X방향 {2:N2},{3:N2} / 세계좌표계={4}" -f [double]$uo[0], [double]$uo[1], [double]$ux0[0], [double]$ux0[1], $doc.GetVariable('WORLDUCS'))
  } catch {}
  # 출력 창 좌표는 '화면 좌표(DCS)' 기준이다: 세계 좌표에서 화면 기준점(TARGET)을 빼야 한다.
  # (이걸 안 빼면 도곽이 아니라 엉뚱한 곳이 찍힌다)
  # 모델 탭이 켜진 뒤에 읽어야 해서 첫 도곽 출력 때 한 번 읽는다
  $script:tgt = $null; $script:twist = 0.0
  function Read-Target {
    if ($script:tgt) { return }
    $script:tgt = @(0.0, 0.0)
    try { $t = $doc.GetVariable('TARGET'); $script:tgt = @([double]$t[0], [double]$t[1]) } catch {}
    try { $script:twist = [double]$doc.GetVariable('VIEWTWIST') } catch {}
    Log ("  화면 기준점(TARGET) {0:0} / {1:0}, 화면 회전 {2:0.###}" -f $script:tgt[0], $script:tgt[1], $script:twist)
  }
  function Convert-ToPlotWin([double]$x, [double]$y) {
    if ([Math]::Abs($script:twist) -gt 1e-9) {
      try {
        $r = $doc.Utility.TranslateCoordinates([double[]]@($x, $y, 0.0), 0, 2, 0)   # 세계 -> 화면(DCS)
        return @([double]$r[0], [double]$r[1])
      } catch {}
    }
    return @(($x - $script:tgt[0]), ($y - $script:tgt[1]))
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
      # 선택 세트를 개체 종류별로 따로 만든다. 사각형은 꼭짓점 4개짜리 폴리선만 (속도)
      $passes = @(
        @{ Name = '블록'; Codes = [int16[]]@(0, 410); Values = [object[]]@('INSERT', 'Model') },
        @{ Name = '사각형'; Codes = [int16[]]@(0, 410, -4, 90, 90, -4); Values = [object[]]@('LWPOLYLINE', 'Model', '<OR', [int]4, [int]5, 'OR>') },
        @{ Name = '폴리선'; Codes = [int16[]]@(0, 410); Values = [object[]]@('LWPOLYLINE', 'Model'); OnlyIfEmpty = '사각형' }
      )
      $passCounts = @{}
      foreach ($pass in $passes) {
        # '사각형' 필터가 안 먹는 ZWCAD 버전이면 폴리선 전체를 직접 본다
        if ($pass.OnlyIfEmpty -and $passCounts[$pass.OnlyIfEmpty] -gt 0) { continue }
        $before = $cands.Count
        $ss = $null
        try {
          $ss = $doc.SelectionSets.Add('FDV' + (Get-Random))
          $ss.Select(5, $missingArg, $missingArg, $pass.Codes, $pass.Values)
          $total = [int]$ss.Count
          Log "  $($pass.Name) 후보 ${total}개 확인 중"
          for ($i = 0; $i -lt $total; $i++) {
            if ($i -gt 0 -and $i % 1000 -eq 0) { Log "  $($pass.Name) 확인 $i/$total" }
            try {
              $e = $ss.Item($i)
              if ($pass.Name -eq '블록') {
                $bn = [string]$e.Name
                if ($bn.StartsWith('*')) { continue }    # 이름 없는 블록(치수 등)은 도곽이 아님
                $mn = $null; $mx = $null
                $e.GetBoundingBox([ref]$mn, [ref]$mx)
                $cands.Add([pscustomobject]@{ Kind = 'block'; Name = $bn; MinX = [double]$mn[0]; MinY = [double]$mn[1]; MaxX = [double]$mx[0]; MaxY = [double]$mx[1] })
              } else {
                $co = [double[]]$e.Coordinates
                if ($co.Count -eq 10 -and [Math]::Abs($co[0] - $co[8]) -lt 1e-6 -and [Math]::Abs($co[1] - $co[9]) -lt 1e-6) { $co = $co[0..7] }
                elseif (-not [bool]$e.Closed) { continue }
                if (Test-RectCoords $co) {
                  $xs = @($co[0], $co[2], $co[4], $co[6]); $ys = @($co[1], $co[3], $co[5], $co[7])
                  $cands.Add([pscustomobject]@{ Kind = 'rect'; Name = ''
                      MinX = ($xs | Measure-Object -Minimum).Minimum; MaxX = ($xs | Measure-Object -Maximum).Maximum
                      MinY = ($ys | Measure-Object -Minimum).Minimum; MaxY = ($ys | Measure-Object -Maximum).Maximum })
                }
              }
            } catch {}
          }
        } catch {
          Log "  $($pass.Name) 찾기 실패(건너뜀): $($_.Exception.Message)"
        } finally {
          if ($ss) { try { $ss.Delete() } catch {} }
        }
        $passCounts[$pass.Name] = $total
        Log "  $($pass.Name)에서 도곽 후보 $($cands.Count - $before)개"
        $total = 0
      }
      try {
        $emin = $doc.GetVariable('EXTMIN'); $emax = $doc.GetVariable('EXTMAX')
        $extW = [double]$emax[0] - [double]$emin[0]; $extH = [double]$emax[1] - [double]$emin[1]
      } catch {}
      if ($extW -le 0 -or $extH -le 0 -or $extW -gt 1e12) { $extW = 1; $extH = 1 }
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
  $parts = @()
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
        $medias = Set-PdfDevice $l
        $ps = Find-PaperScale $w $h
        $m = $null
        if ($ps) { $m = Select-Media $medias $ps.L $ps.S $land }
        if (-not $m) { $ps = $null; $m = Select-Media $medias 841 594 $land }
        if ($m) { Invoke-Com { $l.CanonicalMediaName = $m.Name } | Out-Null; Invoke-Com { $l.PlotRotation = $(if ($m.Rotate) { 1 } else { 0 }) } | Out-Null }
        Invoke-Com { $l.PaperUnits = 1 } | Out-Null   # mm
        # 창 좌표는 화면 좌표(DCS) 기준이라, 도곽 좌표(세계)를 바꿔 넣는다
        Read-Target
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
    if (Test-Path -LiteralPath $part) { $parts += @{ Path = $part; Label = $pg.Label } }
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
  if ($zw -and $created) { try { Invoke-Com { $zw.Quit() } 30 | Out-Null } catch {} }
  if ($zw) { try { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($zw) } catch {} }
  Start-Sleep -Seconds 2
  if ($watcherProc -and -not $watcherProc.HasExited) { try { $watcherProc.Kill() } catch {} }
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
  $result.finished = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ssK')
  if ($ResultFile) { try { Write-Json $ResultFile $result } catch { Log "결과 파일 쓰기 실패: $_" } }
}
if ($result.status -ne 'ok') { exit 1 }
