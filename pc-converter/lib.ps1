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

# 도곽 고르기는 후보가 수천 개일 수 있어 C#으로 계산한다 (빠르고, PowerShell 버전 차이 없음)
if (-not ('FdvFrames' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
public static class FdvFrames {
  static double[] X1, Y1, X2, Y2;
  static double W(int i) { return X2[i] - X1[i]; }
  static double H(int i) { return Y2[i] - Y1[i]; }
  static double A(int i) { return W(i) * H(i); }
  static double Ratio(int i) { return Math.Max(W(i), H(i)) / Math.Min(W(i), H(i)); }
  static bool Paper(int i) { double r = Ratio(i); return r >= 1.33 && r <= 1.52; }
  static bool Sheet(int i) { double r = Ratio(i); return r >= 1.15 && r <= 2.2; }
  // a가 b 안에 (b 크기의 1% 여유)
  static bool Inside(int a, int b) {
    double tx = W(b) * 0.01, ty = H(b) * 0.01;
    return X1[a] >= X1[b] - tx && X2[a] <= X2[b] + tx && Y1[a] >= Y1[b] - ty && Y2[a] <= Y2[b] + ty;
  }
  static readonly double[] PL = { 1189, 841, 594, 420, 297 };
  static readonly double[] PS = { 841, 594, 420, 297, 210 };
  static readonly double[] SC = { 1, 2, 5, 10, 20, 25, 30, 40, 50, 60, 75, 100, 120, 150, 200, 250, 300, 400, 500, 600, 700, 800, 1000, 1200, 1500, 2000, 2500, 3000, 5000 };
  static bool Exact(int i) {
    double L = Math.Max(W(i), H(i)), S = Math.Min(W(i), H(i));
    foreach (double n in SC)
      for (int p = 0; p < PL.Length; p++)
        if (Math.Abs(L / n - PL[p]) <= PL[p] * 0.012 && Math.Abs(S / n - PS[p]) <= PS[p] * 0.012) return true;
    return false;
  }
  public static int[] Select(double[] x1, double[] y1, double[] x2, double[] y2, double extW, double extH) {
    X1 = x1; Y1 = y1; X2 = x2; Y2 = y2;
    int n = x1.Length;
    var valid = new List<int>();
    for (int i = 0; i < n; i++) {
      if (W(i) > 0 && H(i) > 0 && !double.IsNaN(A(i)) && !double.IsInfinity(A(i))) valid.Add(i);
    }
    // 1순위: 표준 용지 x 표준 축척과 딱 맞는 크기(예: A1 1/75 = 63,075 x 44,550)
    var exact = new List<int>();
    foreach (int i in valid) if (Exact(i)) exact.Add(i);
    if (exact.Count > 0) {
      double mx = 0;
      foreach (int i in exact) mx = Math.Max(mx, A(i));
      var ek = new List<int>();
      foreach (int i in exact) if (A(i) >= 0.15 * mx) ek.Add(i);
      int[] r = Finish(ek, extW, extH);
      if (r.Length > 0) return r;
    }
    // 같은 크기끼리 묶기 (약 1.25% 단위). 서로 다른 자리에 2번 이상 나오면 "반복되는 틀"
    var groups = new Dictionary<string, List<int>>();
    foreach (int i in valid) {
      string key = Math.Round(Math.Log(W(i)) * 80) + "x" + Math.Round(Math.Log(H(i)) * 80);
      List<int> g;
      if (!groups.TryGetValue(key, out g)) { g = new List<int>(); groups[key] = g; }
      g.Add(i);
    }
    var repeated = new HashSet<int>();
    foreach (var g in groups.Values) {
      var spots = new HashSet<string>();
      foreach (int i in g) spots.Add(Math.Round(X1[i] / 10) + "," + Math.Round(Y1[i] / 10));
      if (spots.Count >= 2) foreach (int i in g) repeated.Add(i);
    }
    var p = new List<int>();
    foreach (int i in valid) if (Paper(i) || (repeated.Contains(i) && Sheet(i))) p.Add(i);
    if (p.Count == 0) return new int[0];
    // 여러 장을 감싸는 큰 테두리는 뺀다
    var q = new List<int>();
    foreach (int o in p) {
      int inside = 0;
      foreach (int c in p) {
        if (c == o) continue;
        double ac = A(c), ao = A(o);
        if (ac < 0.6 * ao && ac >= 0.03 * ao && Inside(c, o)) { inside++; if (inside >= 2) break; }
      }
      if (inside < 2) q.Add(o);
    }
    if (q.Count == 0) return new int[0];
    double maxA = 0;
    foreach (int i in q) maxA = Math.Max(maxA, A(i));
    var k = new List<int>();
    foreach (int i in q) if (A(i) >= 0.15 * maxA) k.Add(i);
    return Finish(k, extW, extH);
  }
  static int[] Finish(List<int> k, double extW, double extH) {
    // 다른 후보 안에 들어 있는 것(안쪽 테두리, 표제란)은 빼고, 같은 자리 겹침은 하나만
    var keep = new List<int>();
    for (int ii = 0; ii < k.Count; ii++) {
      int c = k[ii]; bool drop = false;
      for (int jj = 0; jj < k.Count; jj++) {
        if (ii == jj) continue;
        int d = k[jj];
        if (Inside(c, d)) {
          bool same = Inside(d, c);
          if (!same || jj < ii) { drop = true; break; }
        }
      }
      if (!drop) keep.Add(c);
    }
    if (keep.Count == 0) return new int[0];
    // 엉뚱한 것을 도곽으로 착각하지 않게: 도곽들이 도면 범위의 상당 부분을 덮어야 한다
    double sum = 0;
    foreach (int i in keep) sum += A(i);
    double ext = Math.Max(extW * extH, 1e-9);
    if (keep.Count == 1 && sum < 0.25 * ext) return new int[0];
    if (keep.Count >= 2 && sum < 0.10 * ext) return new int[0];
    // 읽는 순서: 위 줄부터, 같은 줄은 왼쪽부터
    double avgH = 0;
    foreach (int i in keep) avgH += H(i);
    avgH /= keep.Count;
    keep.Sort(delegate(int a, int b) {
      double ra = -Math.Round(((Y1[a] + Y2[a]) / 2) / (avgH * 0.5));
      double rb = -Math.Round(((Y1[b] + Y2[b]) / 2) / (avgH * 0.5));
      if (ra != rb) return ra.CompareTo(rb);
      return X1[a].CompareTo(X1[b]);
    });
    return keep.ToArray();
  }
}
'@
}

# 도곽 후보(블록·사각형) 중에서 실제 도곽 고르기. 못 찾으면 빈 목록.
# 후보: Kind, Name, MinX, MinY, MaxX, MaxY 를 가진 개체
function Select-Frames($Candidates, [double]$ExtW, [double]$ExtH) {
  $list = @($Candidates)
  if ($list.Count -eq 0) { return @() }
  $x1 = New-Object 'double[]' $list.Count; $y1 = New-Object 'double[]' $list.Count
  $x2 = New-Object 'double[]' $list.Count; $y2 = New-Object 'double[]' $list.Count
  for ($i = 0; $i -lt $list.Count; $i++) {
    $x1[$i] = [double]$list[$i].MinX; $y1[$i] = [double]$list[$i].MinY
    $x2[$i] = [double]$list[$i].MaxX; $y2[$i] = [double]$list[$i].MaxY
  }
  $idx = [FdvFrames]::Select($x1, $y1, $x2, $y2, $ExtW, $ExtH)
  $out = @()
  foreach ($i in $idx) {
    $c = $list[$i]
    $out += [pscustomobject]@{ Kind = $c.Kind; Name = $c.Name; MinX = $x1[$i]; MinY = $y1[$i]; MaxX = $x2[$i]; MaxY = $y2[$i] }
  }
  return $out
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
