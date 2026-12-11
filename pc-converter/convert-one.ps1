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

$result = [ordered]@{ status = 'error'; message = ''; pdfs = @(); pages = 0; missingXrefs = @(); finished = '' }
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
  if ($created) { Invoke-Com { $zw.Visible = [bool]$Visible } | Out-Null }
  Log ("ZWCAD 연결 (" + $(if ($created) { '새로 실행' } else { '이미 실행 중' }) + ")")

  $doc = Invoke-Com { $zw.Documents.Open($Dwg, $true) } 180
  Invoke-Com { $doc.SetVariable('BACKGROUNDPLOT', 0) } | Out-Null

  # ── 외부참조: 경로가 다른 PC 기준이면 이름으로 찾아 다시 연결 ──
  $stopAt = [IO.Path]::GetPathRoot($Dwg)
  if ($NasRoot -and $Dwg.StartsWith($NasRoot, [StringComparison]::OrdinalIgnoreCase)) {
    $share = ($Dwg.Substring($NasRoot.TrimEnd('\').Length).TrimStart('\') -split '\\')[0]
    $stopAt = $NasRoot.TrimEnd('\') + '\' + $share
  }
  $missing = @()
  foreach ($b in @(Invoke-Com { $doc.Blocks })) {
    $isX = $false; try { $isX = [bool]$b.IsXRef } catch {}
    if (-not $isX) { continue }
    $xp = ''; try { $xp = [string]$b.Path } catch {}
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

  # ── PDF 출력 장치 ──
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

  function Set-PdfDevice($l) {
    Invoke-Com { $l.ConfigName = $device } | Out-Null
    Invoke-Com { $l.RefreshPlotDeviceInfo() } | Out-Null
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
    # 2) 모델의 도곽 찾기
    $cands = @()
    $ss = $null
    try {
      $ss = Invoke-Com { $doc.SelectionSets.Add('FDV' + (Get-Random)) }
      $missingArg = [Reflection.Missing]::Value
      Invoke-Com { $ss.Select(5, $missingArg, $missingArg, [int16[]]@(0, 410), [object[]]@('INSERT,LWPOLYLINE', 'Model')) } | Out-Null
      $ents = $ss
    } catch {
      Log "  선택 필터를 못 써서 모델 전체를 훑어요 ($_)"
      $ents = Invoke-Com { $doc.ModelSpace }
    }
    $n = 0
    foreach ($e in $ents) {
      $n++; if ($n -gt 60000) { Log '  개체가 너무 많아 6만 개까지만 봤어요'; break }
      try {
        $on = [string]$e.ObjectName
        if ($on -eq 'AcDbBlockReference') {
          $mn = $null; $mx = $null
          $e.GetBoundingBox([ref]$mn, [ref]$mx)
          $cands += [pscustomobject]@{ Kind = 'block'; Name = [string]$e.Name; MinX = $mn[0]; MinY = $mn[1]; MaxX = $mx[0]; MaxY = $mx[1] }
        } elseif ($on -eq 'AcDbPolyline') {
          if (-not [bool]$e.Closed) { continue }
          $co = [double[]]$e.Coordinates
          if ($co.Count -eq 10 -and $co[0] -eq $co[8] -and $co[1] -eq $co[9]) { $co = $co[0..7] }
          if (Test-RectCoords $co) {
            $xs = @($co[0], $co[2], $co[4], $co[6]); $ys = @($co[1], $co[3], $co[5], $co[7])
            $cands += [pscustomobject]@{ Kind = 'rect'; Name = ''
              MinX = ($xs | Measure-Object -Minimum).Minimum; MaxX = ($xs | Measure-Object -Maximum).Maximum
              MinY = ($ys | Measure-Object -Minimum).Minimum; MaxY = ($ys | Measure-Object -Maximum).Maximum }
          }
        }
      } catch {}
    }
    if ($ss) { try { $ss.Delete() } catch {} }
    $emin = Invoke-Com { $doc.GetVariable('EXTMIN') }; $emax = Invoke-Com { $doc.GetVariable('EXTMAX') }
    $extW = [double]$emax[0] - [double]$emin[0]; $extH = [double]$emax[1] - [double]$emin[1]
    if ($extW -le 0 -or $extH -le 0 -or $extW -gt 1e12) { $extW = 1; $extH = 1 }
    $frames = @(Select-Frames $cands $extW $extH)
    Log "  도곽 후보 $($cands.Count)개 중 도곽 $($frames.Count)장"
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
        Invoke-Com { $l.SetWindowToPlot([double[]]@($f.MinX, $f.MinY), [double[]]@($f.MaxX, $f.MaxY)) } | Out-Null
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
  if ($result.missingXrefs.Count -gt 0) { $msg += ' 외부참조 ' + ($result.missingXrefs -join ', ') + '를 못 찾아서 그 부분은 빠졌어요.' }
  $result.message = $msg
  Log "  완료: $($outs -join ', ') ($($parts.Count)페이지)"
} catch {
  $result.status = 'error'
  $result.message = [string]$_.Exception.Message
  Log "  실패: $($_.Exception.Message)"
} finally {
  if ($doc) { try { Invoke-Com { $doc.Close($false) } 30 | Out-Null } catch {} }
  if ($zw -and $created) { try { Invoke-Com { $zw.Quit() } 30 | Out-Null } catch {} }
  if ($zw) { try { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($zw) } catch {} }
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
  $result.finished = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ssK')
  if ($ResultFile) { try { Write-Json $ResultFile $result } catch { Log "결과 파일 쓰기 실패: $_" } }
}
if ($result.status -ne 'ok') { exit 1 }
