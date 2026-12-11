# 현장 문서 PDF 변환기 - 계산용 함수 모음 (ZWCAD 없이도 시험할 수 있는 부분)

$script:Papers = @(
  @{ Name = 'A0'; L = 1189.0; S = 841.0 },
  @{ Name = 'A1'; L = 841.0;  S = 594.0 },
  @{ Name = 'A2'; L = 594.0;  S = 420.0 },
  @{ Name = 'A3'; L = 420.0;  S = 297.0 },
  @{ Name = 'A4'; L = 297.0;  S = 210.0 }
)
$script:Scales = @(1, 2, 5, 10, 20, 25, 30, 40, 50, 60, 75, 100, 120, 150, 200, 250, 300, 400, 500, 600, 700, 800, 1000, 1200, 1500, 2000, 2500, 3000, 5000)

# NAS 앱 경로 '/공유폴더/a/b.dwg' -> '\\NAS\공유폴더\a\b.dwg'
function ConvertTo-UncPath([string]$NasRoot, [string]$DavPath) {
  $segs = @($DavPath -split '/' | Where-Object { $_ -ne '' })
  if ($segs.Count -lt 2) { throw "경로가 올바르지 않아요: $DavPath" }
  foreach ($s in $segs) { if ($s -eq '..' -or $s -eq '.') { throw "경로가 올바르지 않아요: $DavPath" } }
  return ($NasRoot.TrimEnd('\') + '\' + ($segs -join '\'))
}

# UNC 경로 -> NAS 앱 경로
function ConvertTo-DavPath([string]$NasRoot, [string]$Unc) {
  $rest = $Unc.Substring($NasRoot.TrimEnd('\').Length).TrimStart('\')
  return '/' + ($rest -replace '\\', '/')
}

# 파일 이름에 못 쓰는 글자 바꾸기
function Get-SafeName([string]$s) {
  $bad = [IO.Path]::GetInvalidFileNameChars() + [char[]]'\/:*?"<>|'
  $out = -join ($s.ToCharArray() | ForEach-Object { if ($bad -contains $_) { '_' } else { $_ } })
  return $out.Trim().TrimEnd('.')
}

# 가로·세로 비가 A 계열 용지(1:1.414)에 가까운지
function Test-PaperRatio([double]$W, [double]$H) {
  if ($W -le 0 -or $H -le 0) { return $false }
  $r = [Math]::Max($W, $H) / [Math]::Min($W, $H)
  return ($r -ge 1.33 -and $r -le 1.52)
}

# 도곽 크기로 축척·용지 알아내기 (도면 단위 mm 기준). 예: 84100 x 59400 -> A1, 1/100
function Find-PaperScale([double]$W, [double]$H) {
  $L = [Math]::Max($W, $H); $S = [Math]::Min($W, $H)
  $best = $null; $bestErr = 1.0
  foreach ($n in $script:Scales) {
    foreach ($p in $script:Papers) {
      $eL = [Math]::Abs($L / $n - $p.L) / $p.L
      $eS = [Math]::Abs($S / $n - $p.S) / $p.S
      if ($eL -lt 0.025 -and $eS -lt 0.035) {
        $err = $eL + $eS
        if ($err -lt $bestErr) { $bestErr = $err; $best = @{ N = $n; Paper = $p.Name; L = $p.L; S = $p.S } }
      }
    }
  }
  return $best
}

# 용지 이름에서 크기(mm) 읽기. 예: ISO_full_bleed_A1_(841.00_x_594.00_MM)
function Get-MediaSize([string]$Name) {
  $m = [regex]::Match($Name, '([\d.]+)\s*[_ ]?\s*x\s*[_ ]?\s*([\d.]+)\s*[_ ]?\s*(MM|Inches|in)', 'IgnoreCase')
  if (-not $m.Success) { return $null }
  $w = [double]::Parse($m.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
  $h = [double]::Parse($m.Groups[2].Value, [Globalization.CultureInfo]::InvariantCulture)
  if ($m.Groups[3].Value -notmatch '^MM$') { $w *= 25.4; $h *= 25.4 }
  return @{ W = $w; H = $h }
}

# 장치가 가진 용지 중 원하는 크기 고르기. 방향이 반대면 90도 돌려서 쓴다.
function Select-Media([string[]]$Medias, [double]$L, [double]$S, [bool]$Landscape) {
  $found = @()
  foreach ($name in $Medias) {
    $sz = Get-MediaSize $name
    if ($null -eq $sz) { continue }
    $mL = [Math]::Max($sz.W, $sz.H); $mS = [Math]::Min($sz.W, $sz.H)
    if ([Math]::Abs($mL - $L) -gt 3 -or [Math]::Abs($mS - $S) -gt 3) { continue }
    $mediaLandscape = $sz.W -ge $sz.H
    $score = 0
    if ($name -match 'full.?bleed|expand|무여백') { $score += 2 }
    if ($mediaLandscape -eq $Landscape) { $score += 1 }
    $found += @{ Name = $name; Rotate = ($mediaLandscape -ne $Landscape); Score = $score }
  }
  if ($found.Count -eq 0) { return $null }
  return ($found | Sort-Object { -$_.Score } | Select-Object -First 1)
}

function Get-Area($c) { return ($c.MaxX - $c.MinX) * ($c.MaxY - $c.MinY) }

# a가 b 안에 들어 있는지 (b 크기의 1% 여유)
function Test-Inside($a, $b) {
  $tx = ($b.MaxX - $b.MinX) * 0.01; $ty = ($b.MaxY - $b.MinY) * 0.01
  return ($a.MinX -ge $b.MinX - $tx -and $a.MaxX -le $b.MaxX + $tx -and $a.MinY -ge $b.MinY - $ty -and $a.MaxY -le $b.MaxY + $ty)
}

# 도곽 후보(블록·사각형) 중에서 실제 도곽 고르기. 못 찾으면 빈 목록.
# 후보: @{ Kind='block'|'rect'; Name; MinX; MinY; MaxX; MaxY }
function Select-Frames($Candidates, [double]$ExtW, [double]$ExtH) {
  $all = @($Candidates | ForEach-Object {
      [pscustomobject]@{ Kind = $_.Kind; Name = $_.Name; MinX = [double]$_.MinX; MinY = [double]$_.MinY; MaxX = [double]$_.MaxX; MaxY = [double]$_.MaxY }
    } | Where-Object { ($_.MaxX - $_.MinX) -gt 0 -and ($_.MaxY - $_.MinY) -gt 0 })
  # 도곽 후보: A 계열 비율이거나, 같은 크기가 여러 번 반복되는 것
  $groups = @{}
  foreach ($c in $all) {
    $w = $c.MaxX - $c.MinX; $h = $c.MaxY - $c.MinY
    $key = ('{0}x{1}' -f [Math]::Round([Math]::Log($w) * 80), [Math]::Round([Math]::Log($h) * 80))   # 약 1.25% 단위로 크기 묶기
    if (-not $groups.ContainsKey($key)) { $groups[$key] = New-Object 'System.Collections.Generic.List[object]' }
    $groups[$key].Add($c)
  }
  $repeated = @{}
  foreach ($k in $groups.Keys) {
    # 같은 자리에 겹친 것(블록과 그 안의 사각형 등)은 한 번으로 센다
    $spots = @($groups[$k] | ForEach-Object { '{0:F0},{1:F0}' -f ($_.MinX / 10), ($_.MinY / 10) } | Select-Object -Unique)
    if ($spots.Count -ge 2) { foreach ($c in $groups[$k]) { $repeated[[System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($c)] = $true } }
  }
  $p = @($all | Where-Object {
      (Test-PaperRatio ($_.MaxX - $_.MinX) ($_.MaxY - $_.MinY)) -or
      ($repeated.ContainsKey([System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($_)) -and (Test-SheetRatio ($_.MaxX - $_.MinX) ($_.MaxY - $_.MinY)))
    })
  if ($p.Count -eq 0) { return @() }
  # 여러 장을 감싸는 큰 테두리는 도곽이 아니다
  $p = @($p | Where-Object {
      $outer = $_; $inside = 0
      foreach ($o in $p) { if (-not [object]::ReferenceEquals($o, $outer) -and (Get-Area $o) -lt 0.6 * (Get-Area $outer) -and (Get-Area $o) -ge 0.03 * (Get-Area $outer) -and (Test-Inside $o $outer)) { $inside++ } }
      $inside -lt 2
    })
  if ($p.Count -eq 0) { return @() }
  $maxA = ($p | ForEach-Object { Get-Area $_ } | Measure-Object -Maximum).Maximum
  $k = @($p | Where-Object { (Get-Area $_) -ge 0.15 * $maxA })
  # 다른 후보 안에 들어 있는 것(안쪽 테두리, 표제란 등)은 뺀다. 같은 자리 겹침은 하나만 남긴다.
  $keep = @()
  for ($i = 0; $i -lt $k.Count; $i++) {
    $c = $k[$i]; $drop = $false
    for ($j = 0; $j -lt $k.Count; $j++) {
      if ($i -eq $j) { continue }
      $d = $k[$j]
      if (Test-Inside $c $d) {
        $same = (Test-Inside $d $c)
        if (-not $same -or $j -lt $i) { $drop = $true; break }
      }
    }
    if (-not $drop) { $keep += $c }
  }
  if ($keep.Count -eq 0) { return @() }
  # 엉뚱한 사각형 하나를 도곽으로 착각하지 않도록: 여러 장이거나, 도면 범위의 상당 부분을 덮어야 한다
  $sum = ($keep | ForEach-Object { Get-Area $_ } | Measure-Object -Sum).Sum
  $ext = [Math]::Max($ExtW * $ExtH, 1e-9)
  if ($keep.Count -eq 1 -and $sum -lt 0.25 * $ext) { return @() }
  if ($keep.Count -eq 2 -and $sum -lt 0.05 * $ext) { return @() }
  return @(Sort-Frames $keep)
}

# 도면 한 장으로 볼 만한 가로세로 비 (반복되는 틀일 때 쓰는 넓은 기준)
function Test-SheetRatio([double]$W, [double]$H) {
  if ($W -le 0 -or $H -le 0) { return $false }
  $r = [Math]::Max($W, $H) / [Math]::Min($W, $H)
  return ($r -ge 1.15 -and $r -le 2.2)
}

# 읽는 순서로 정렬: 위 줄부터, 같은 줄은 왼쪽부터
function Sort-Frames($Frames) {
  $f = @($Frames)
  if ($f.Count -le 1) { return $f }
  $h = ($f | ForEach-Object { $_.MaxY - $_.MinY } | Measure-Object -Average).Average
  return @($f | Sort-Object @{ Expression = { -[Math]::Round((($_.MinY + $_.MaxY) / 2) / ($h * 0.5)) } }, @{ Expression = { $_.MinX } })
}

# 사각형 폴리선인지 (꼭짓점 4개가 상자 네 모서리)
function Test-RectCoords([double[]]$Coords) {
  if ($Coords.Count -ne 8) { return $false }
  $xs = @($Coords[0], $Coords[2], $Coords[4], $Coords[6]); $ys = @($Coords[1], $Coords[3], $Coords[5], $Coords[7])
  $minX = ($xs | Measure-Object -Minimum).Minimum; $maxX = ($xs | Measure-Object -Maximum).Maximum
  $minY = ($ys | Measure-Object -Minimum).Minimum; $maxY = ($ys | Measure-Object -Maximum).Maximum
  $tol = [Math]::Max($maxX - $minX, $maxY - $minY) * 0.001
  for ($i = 0; $i -lt 4; $i++) {
    $okX = ([Math]::Abs($xs[$i] - $minX) -le $tol) -or ([Math]::Abs($xs[$i] - $maxX) -le $tol)
    $okY = ([Math]::Abs($ys[$i] - $minY) -le $tol) -or ([Math]::Abs($ys[$i] - $maxY) -le $tol)
    if (-not ($okX -and $okY)) { return $false }
  }
  return $true
}

# 외부참조 파일 찾기: 적힌 경로 -> 도면 폴더 기준 상대경로 -> 같은 이름을 도면 폴더와 위 폴더들에서 검색
function Find-XrefFile([string]$XrefPath, [string]$DwgDir, [string]$StopAt) {
  if ([string]::IsNullOrWhiteSpace($XrefPath)) { return $null }
  if ([IO.Path]::IsPathRooted($XrefPath) -and (Test-Path -LiteralPath $XrefPath)) { return $XrefPath }
  $rel = Join-Path $DwgDir $XrefPath
  if (Test-Path -LiteralPath $rel) { return (Resolve-Path -LiteralPath $rel).ProviderPath }
  $name = Split-Path -Leaf $XrefPath
  if (-not $name.ToLower().EndsWith('.dwg')) { $name += '.dwg' }
  # 1) 도면 폴더와 그 아래 2단계
  $hit = Get-ChildItem -LiteralPath $DwgDir -Filter $name -Recurse -Depth 2 -File -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($hit) { return $hit.FullName }
  # 2) 위 폴더로 올라가며 (공유 폴더 맨 위까지), 각 폴더와 그 아래 1단계
  $dir = Split-Path -Parent $DwgDir
  while ($dir -and $dir.Length -ge $StopAt.Length) {
    $hit = Get-ChildItem -LiteralPath $dir -Filter $name -Recurse -Depth 1 -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hit) { return $hit.FullName }
    if ($dir.TrimEnd('\') -eq $StopAt.TrimEnd('\')) { break }
    $dir = Split-Path -Parent $dir
  }
  return $null
}

# 결과 파일 쓰기 (BOM 없는 UTF-8)
function Write-Json([string]$Path, $Object) {
  $json = $Object | ConvertTo-Json -Depth 5
  [IO.File]::WriteAllText($Path, $json, (New-Object Text.UTF8Encoding $false))
}

# 글꼴 파일이 이 PC에 있는지 (ZWCAD 지원 폴더, 윈도우 글꼴 폴더, 도면 폴더)
function Test-FontAvailable([string]$File, [string[]]$SearchDirs) {
  if ([string]::IsNullOrWhiteSpace($File)) { return $true }
  $name = Split-Path -Leaf $File.Trim()
  if ([IO.Path]::IsPathRooted($File) -and (Test-Path -LiteralPath $File)) { return $true }
  $cands = @($name)
  if (-not [IO.Path]::GetExtension($name)) { $cands += ($name + '.shx'); $cands += ($name + '.ttf') }
  foreach ($d in $SearchDirs) {
    if ([string]::IsNullOrWhiteSpace($d)) { continue }
    foreach ($c in $cands) { if (Test-Path -LiteralPath (Join-Path $d $c)) { return $true } }
  }
  # 트루타입은 파일 이름이 달라도 설치돼 있으면 된다 (예: Dotum.ttf → gulim.ttc 안의 돋움)
  $ext = [IO.Path]::GetExtension($name).ToLower()
  if ($ext -in @('.ttf', '.ttc', '.otf')) {
    $face = [IO.Path]::GetFileNameWithoutExtension($name).ToLower()
    foreach ($n in (Get-InstalledFontNames)) { if ($n.ToLower().Contains($face)) { return $true } }
  }
  return $false
}

$script:FontNames = $null
function Get-InstalledFontNames {
  if ($null -ne $script:FontNames) { return $script:FontNames }
  $names = @()
  foreach ($key in @('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts', 'HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts')) {
    try {
      $item = Get-ItemProperty -Path $key -ErrorAction Stop
      foreach ($p in $item.PSObject.Properties) { if ($p.Name -notlike 'PS*') { $names += $p.Name; $names += [string]$p.Value } }
    } catch {}
  }
  $script:FontNames = $names
  return $names
}
