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
  // 마지막 Select가 '표준 용지 크기와 딱 맞는 도곽'으로 결정됐는지
  public static bool LastExact;
  public static int[] Select(double[] x1, double[] y1, double[] x2, double[] y2, double extW, double extH) {
    return Select(x1, y1, x2, y2, extW, extH, null);
  }
  // isRect: 후보가 사각형 폴리선인지 (블록이 아니라 직접 그린 테두리)
  public static int[] Select(double[] x1, double[] y1, double[] x2, double[] y2, double extW, double extH, bool[] isRect) {
    X1 = x1; Y1 = y1; X2 = x2; Y2 = y2;
    LastExact = false;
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
      // 같은 도면에 표준 크기는 아니지만 비슷한 크기의 사각형 테두리가 반복되는 장(예: 상세도 칸 테두리만 있는 장)이 있으면 함께.
      // 블록은 넣지 않는다 (도곽 옆의 치수 안내·지시선 블록을 장으로 착각하지 않게)
      var regroups = new Dictionary<string, List<int>>();
      foreach (int i in valid) {
        if (isRect == null || !isRect[i]) continue;
        if (exact.Contains(i) || !Sheet(i) || A(i) < 0.5 * mx || A(i) > 1.5 * mx) continue;
        bool hit = false;
        foreach (int e in ek) if (Overlap(i, e)) { hit = true; break; }
        if (hit) continue;
        string key = Math.Round(Math.Log(W(i)) * 80) + "x" + Math.Round(Math.Log(H(i)) * 80);
        List<int> g;
        if (!regroups.TryGetValue(key, out g)) { g = new List<int>(); regroups[key] = g; }
        g.Add(i);
      }
      foreach (var g in regroups.Values) {
        var spots = new HashSet<string>();
        foreach (int i in g) spots.Add(Math.Round(X1[i] / 10) + "," + Math.Round(Y1[i] / 10));
        if (spots.Count >= 2) ek.AddRange(g);
      }
      // 표준 크기 도곽은 확실한 증거라, 멀리 떨어진 개체로 도면 범위가 부풀어도 버리지 않는다 (덮는 비율 기준을 낮춤)
      int[] r = Finish(ek, extW, extH, 0.02);
      if (r.Length > 0) { LastExact = true; return r; }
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
  // 두 상자가 겹치는지 (닿기만 하는 것은 겹침 아님)
  static bool Overlap(int a, int b) {
    double tx = Math.Min(W(a), W(b)) * 0.01, ty = Math.Min(H(a), H(b)) * 0.01;
    return X1[a] < X2[b] - tx && X1[b] < X2[a] - tx && Y1[a] < Y2[b] - ty && Y1[b] < Y2[a] - ty;
  }
  static int[] Finish(List<int> k, double extW, double extH, double minCover = -1) {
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
    if (minCover >= 0) { if (sum < minCover * ext) return new int[0]; }
    else {
      if (keep.Count == 1 && sum < 0.25 * ext) return new int[0];
      if (keep.Count >= 2 && sum < 0.10 * ext) return new int[0];
    }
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
  $isRect = New-Object 'bool[]' $list.Count
  for ($i = 0; $i -lt $list.Count; $i++) { $isRect[$i] = ([string]$list[$i].Kind -eq 'rect') }
  $idx = [FdvFrames]::Select($x1, $y1, $x2, $y2, $ExtW, $ExtH, $isRect)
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
# $Deadline: 이 시각이 지나면 위 폴더 찾기를 그만둔다 (NAS 맨 위 폴더는 넓어서 오래 걸릴 수 있음)
# $MaxUp: 도면 폴더에서 위로 몇 단계까지만 올라가 볼지 (백도면은 보통 가까이 있다)
function Find-XrefFile([string]$XrefPath, [string]$DwgDir, [string]$StopAt, [datetime]$Deadline = [datetime]::MaxValue, [int]$MaxUp = 2) {
  if ([string]::IsNullOrWhiteSpace($XrefPath)) { return $null }
  if ([IO.Path]::IsPathRooted($XrefPath) -and (Test-Path -LiteralPath $XrefPath)) { return $XrefPath }
  $rel = Join-Path $DwgDir $XrefPath
  if (Test-Path -LiteralPath $rel) { return (Resolve-Path -LiteralPath $rel).ProviderPath }
  $name = Split-Path -Leaf $XrefPath
  if (-not $name.ToLower().EndsWith('.dwg')) { $name += '.dwg' }
  # 1) 도면 폴더와 그 아래 2단계
  $hit = Get-ChildItem -LiteralPath $DwgDir -Filter $name -Recurse -Depth 2 -File -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($hit) { return $hit.FullName }
  # 2) 위 폴더로 $MaxUp 단계까지 올라가며 (공유 폴더 맨 위는 넘지 않음), 각 폴더와 그 아래 2단계
  $dir = Split-Path -Parent $DwgDir; $up = 0
  while ($dir -and $dir.Length -ge $StopAt.Length -and $up -lt $MaxUp) {
    $up++
    if ((Get-Date) -gt $Deadline) { return $null }
    $hit = Get-ChildItem -LiteralPath $dir -Filter $name -Recurse -Depth 2 -File -ErrorAction SilentlyContinue | Select-Object -First 1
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

# ── 출력 위치 자동 보정용: ZWCAD가 만든 PDF에서 선이 그려진 범위(bbox)를 읽는다 ──
# 다른 레이어를 다 끄고 '시험용 사각형'만 출력한 PDF를 읽어, 그 사각형이 종이의 어디에 찍혔는지 잰다.
if (-not ('FdvPdf' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.IO.Compression;
using System.Text;
using System.Collections.Generic;
using System.Globalization;
public static class FdvPdf {
  static byte[] Inflate(byte[] data, int start, int len) {
    // zlib 머리 2바이트를 건너뛰고 deflate 풀기
    try {
      using (var ms = new MemoryStream(data, start + 2, len - 2))
      using (var ds = new DeflateStream(ms, CompressionMode.Decompress))
      using (var o = new MemoryStream()) { ds.CopyTo(o); return o.ToArray(); }
    } catch { return null; }
  }
  static int Find(byte[] b, string s, int from) {
    byte[] p = Encoding.ASCII.GetBytes(s);
    for (int i = from; i <= b.Length - p.Length; i++) {
      int k = 0; while (k < p.Length && b[i + k] == p[k]) k++;
      if (k == p.Length) return i;
    }
    return -1;
  }
  // 결과: [페이지폭, 페이지높이, minX, minY, maxX, maxY] (pt, 아래가 0). 선이 없으면 길이 2.
  public static double[] PathBBox(string file) {
    byte[] b = File.ReadAllBytes(file);
    string head = Encoding.ASCII.GetString(b);
    double pw = 0, ph = 0;
    var mb = System.Text.RegularExpressions.Regex.Match(head, @"/MediaBox\s*\[\s*([-\d.]+)\s+([-\d.]+)\s+([-\d.]+)\s+([-\d.]+)\s*\]");
    if (mb.Success) {
      pw = double.Parse(mb.Groups[3].Value, CultureInfo.InvariantCulture) - double.Parse(mb.Groups[1].Value, CultureInfo.InvariantCulture);
      ph = double.Parse(mb.Groups[4].Value, CultureInfo.InvariantCulture) - double.Parse(mb.Groups[2].Value, CultureInfo.InvariantCulture);
    }
    var box = new double[] { double.MaxValue, double.MaxValue, double.MinValue, double.MinValue };
    int pos = 0;
    while (true) {
      int s = Find(b, "stream", pos); if (s < 0) break;
      if (s >= 3 && b[s - 3] == 'e' && b[s - 2] == 'n' && b[s - 1] == 'd') { pos = s + 6; continue; }
      int d0 = s + 6; if (d0 < b.Length && b[d0] == '\r') d0++; if (d0 < b.Length && b[d0] == '\n') d0++;
      int e = Find(b, "endstream", d0); if (e < 0) break;
      int dictStart = Math.Max(0, s - 300);
      string dict = Encoding.ASCII.GetString(b, dictStart, s - dictStart);
      dict = dict.Substring(dict.LastIndexOf("<<") >= 0 ? dict.LastIndexOf("<<") : 0);
      byte[] content;
      if (dict.Contains("/FlateDecode")) content = Inflate(b, d0, e - d0);
      else if (dict.Contains("/Filter")) content = null;
      else { content = new byte[e - d0]; Array.Copy(b, d0, content, 0, e - d0); }
      if (content != null) {
        string cs = Encoding.ASCII.GetString(content);
        if (pw <= 0) {
          // 페이지 정보가 압축된 개체 묶음 안에 있는 PDF도 있다
          var mb2 = System.Text.RegularExpressions.Regex.Match(cs, @"/MediaBox\s*\[\s*([-\d.]+)\s+([-\d.]+)\s+([-\d.]+)\s+([-\d.]+)\s*\]");
          if (mb2.Success) {
            pw = double.Parse(mb2.Groups[3].Value, CultureInfo.InvariantCulture) - double.Parse(mb2.Groups[1].Value, CultureInfo.InvariantCulture);
            ph = double.Parse(mb2.Groups[4].Value, CultureInfo.InvariantCulture) - double.Parse(mb2.Groups[2].Value, CultureInfo.InvariantCulture);
          }
        }
        Scan(cs, box);
      }
      pos = e + 9;
    }
    if (box[0] == double.MaxValue) return new double[] { pw, ph };
    return new double[] { pw, ph, box[0], box[1], box[2], box[3] };
  }
  // 그려지는 길(S, f 등)의 점만 모은다. 자르기 길(W n)은 뺀다. cm 변환과 q/Q를 따른다.
  static void Scan(string c, double[] box) {
    if (c.IndexOf(" m", StringComparison.Ordinal) < 0 && c.IndexOf(" re", StringComparison.Ordinal) < 0) return;
    var ctm = new double[] { 1, 0, 0, 1, 0, 0 };
    var stack = new Stack<double[]>();
    var nums = new List<double>();
    var path = new List<double>();
    bool inText = false;
    int i = 0, n = c.Length;
    while (i < n) {
      char ch = c[i];
      if (char.IsWhiteSpace(ch)) { i++; continue; }
      if (ch == '(') { int depth = 0; while (i < n) { if (c[i] == '\\') { i += 2; continue; } if (c[i] == '(') depth++; else if (c[i] == ')') { depth--; if (depth == 0) { i++; break; } } i++; } nums.Clear(); continue; }
      if (ch == '[' || ch == ']' || ch == '<' || ch == '>' || ch == '/' ) {
        int j = i + 1; while (j < n && !char.IsWhiteSpace(c[j]) && "[]<>/()".IndexOf(c[j]) < 0) j++; i = j; continue;
      }
      int st = i; while (i < n && !char.IsWhiteSpace(c[i]) && "[]<>/()".IndexOf(c[i]) < 0) i++;
      if (i == st) { i++; nums.Clear(); continue; }
      string t = c.Substring(st, i - st);
      double v;
      if ((char.IsDigit(t[0]) || t[0] == '-' || t[0] == '.' || t[0] == '+') && double.TryParse(t, NumberStyles.Float, CultureInfo.InvariantCulture, out v)) { nums.Add(v); continue; }
      switch (t) {
        case "BT": inText = true; break;
        case "ET": inText = false; break;
        case "q": stack.Push((double[])ctm.Clone()); break;
        case "Q": if (stack.Count > 0) ctm = stack.Pop(); break;
        case "cm":
          if (nums.Count >= 6) {
            int k = nums.Count - 6;
            double a = nums[k], bb = nums[k + 1], cc = nums[k + 2], dd = nums[k + 3], ee = nums[k + 4], ff = nums[k + 5];
            ctm = new double[] {
              a * ctm[0] + bb * ctm[2], a * ctm[1] + bb * ctm[3],
              cc * ctm[0] + dd * ctm[2], cc * ctm[1] + dd * ctm[3],
              ee * ctm[0] + ff * ctm[2] + ctm[4], ee * ctm[1] + ff * ctm[3] + ctm[5] };
          }
          break;
        case "m": case "l":
          if (!inText && nums.Count >= 2) Add(path, ctm, nums[nums.Count - 2], nums[nums.Count - 1]); break;
        case "c":
          if (!inText && nums.Count >= 6) { for (int k = nums.Count - 6; k < nums.Count; k += 2) Add(path, ctm, nums[k], nums[k + 1]); } break;
        case "v": case "y":
          if (!inText && nums.Count >= 4) { for (int k = nums.Count - 4; k < nums.Count; k += 2) Add(path, ctm, nums[k], nums[k + 1]); } break;
        case "re":
          if (!inText && nums.Count >= 4) {
            int k = nums.Count - 4; double x = nums[k], y = nums[k + 1], w = nums[k + 2], h = nums[k + 3];
            Add(path, ctm, x, y); Add(path, ctm, x + w, y); Add(path, ctm, x, y + h); Add(path, ctm, x + w, y + h);
          }
          break;
        case "S": case "s": case "f": case "F": case "f*": case "B": case "B*": case "b": case "b*":
          for (int k = 0; k + 1 < path.Count; k += 2) {
            box[0] = Math.Min(box[0], path[k]); box[1] = Math.Min(box[1], path[k + 1]);
            box[2] = Math.Max(box[2], path[k]); box[3] = Math.Max(box[3], path[k + 1]);
          }
          path.Clear(); break;
        case "n": path.Clear(); break;
      }
      nums.Clear();
    }
  }
  static void Add(List<double> p, double[] m, double x, double y) {
    p.Add(m[0] * x + m[2] * y + m[4]); p.Add(m[1] * x + m[3] * y + m[5]);
  }
}
'@
}

# 시험용 사각형이 찍힌 위치로 '창 좌표와 실제 찍힌 곳의 차이(d)'를 계산한다.
# 요청한 창의 가운데(WinCX,WinCY)가 종이 가운데에 오고, 실제로는 (창 + d)가 찍힌다고 본다.
# 사각형(가운데 ProbeCX,ProbeCY, 폭 ProbeW, 높이 ProbeH)이 PDF의 BBox(pt)에 찍혔다면
#   Probe = WinC + d + (BBox가운데 - 종이가운데) * (모델 단위 / pt)
function Get-ProbeOffset([double[]]$BBox, [double]$ProbeCX, [double]$ProbeCY, [double]$ProbeW, [double]$ProbeH, [double]$WinCX, [double]$WinCY) {
  if ($null -eq $BBox -or $BBox.Count -lt 6) { return $null }
  $pw = $BBox[0]; $ph = $BBox[1]
  if ($pw -le 0 -or $ph -le 0) { return $null }   # 종이 크기를 모르면 계산하지 않는다
  $bw = $BBox[4] - $BBox[2]; $bh = $BBox[5] - $BBox[3]
  if ($bw -le 0 -or $bh -le 0) { return $null }
  $sx = $ProbeW / $bw; $sy = $ProbeH / $bh
  # 가로세로 축척이 크게 다르면(돌아갔거나 잘렸으면) 믿지 않는다
  if ([Math]::Abs($sx - $sy) / [Math]::Max($sx, $sy) -gt 0.08) { return $null }
  $s = ($sx + $sy) / 2
  $px = ($BBox[2] + $BBox[4]) / 2 - $pw / 2
  $py = ($BBox[3] + $BBox[5]) / 2 - $ph / 2
  return @{ DX = $ProbeCX - $WinCX - $px * $s; DY = $ProbeCY - $WinCY - $py * $s; Scale = $s }
}

# 선택 필터의 블록 이름에서 와일드카드 글자를 그대로 쓰게 막기
function Get-WildcardEscaped([string]$Name) {
  $sb = New-Object Text.StringBuilder
  foreach ($ch in $Name.ToCharArray()) { if ('#@.*?~[]-,`'.IndexOf($ch) -ge 0) { [void]$sb.Append('`') }; [void]$sb.Append($ch) }
  return $sb.ToString()
}

# 도면 범위가 멀리 떨어진 개체 때문에 비정상적으로 크면, 후보(블록)들로 범위를 다시 잡는다.
# 큰 후보 10개의 가운데 크기보다 20배 넘게 큰 후보는 '떨어진 개체'로 보고 뺀다.
# 결과: Changed, W, H, Outliers(뺀 후보)
function Get-RobustExtents($Candidates, [double]$ExtW, [double]$ExtH) {
  $list = @($Candidates)
  $res = @{ Changed = $false; W = $ExtW; H = $ExtH; Outliers = @() }
  if ($list.Count -lt 2) { return $res }
  $sizes = @($list | ForEach-Object { [Math]::Max($_.MaxX - $_.MinX, $_.MaxY - $_.MinY) } | Sort-Object -Descending)
  $top = @($sizes | Select-Object -First 10)
  $med = $top[[int][Math]::Floor(($top.Count - 1) / 2)]
  if ($top.Count -ge 3) { $med = $top[[int][Math]::Floor($top.Count / 2)] }
  if ($med -le 0) { return $res }
  $out = @(); $keep = @()
  foreach ($c in $list) {
    $L = [Math]::Max($c.MaxX - $c.MinX, $c.MaxY - $c.MinY)
    if ($L -gt 20 * $med) { $out += $c } else { $keep += $c }
  }
  if ($keep.Count -eq 0) { return $res }
  $x1 = ($keep | Measure-Object -Property MinX -Minimum).Minimum; $x2 = ($keep | Measure-Object -Property MaxX -Maximum).Maximum
  $y1 = ($keep | Measure-Object -Property MinY -Minimum).Minimum; $y2 = ($keep | Measure-Object -Property MaxY -Maximum).Maximum
  $w = $x2 - $x1; $h = $y2 - $y1
  # 원래 범위가 블록들 범위보다 5배 넘게 클 때만 바꾼다
  if ([Math]::Max($ExtW, $ExtH) -gt 5 * [Math]::Max($w, $h) -and $w -gt 0 -and $h -gt 0) {
    $res.Changed = $true; $res.W = $w; $res.H = $h; $res.Outliers = $out
  }
  return $res
}
