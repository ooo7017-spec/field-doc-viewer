# pwsh -File tests/lib.tests.ps1  (리눅스/윈도우 어디서나)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../lib.ps1"
$fail = 0
function Check($name, $cond) { if ($cond) { Write-Host "ok   $name" } else { Write-Host "FAIL $name"; $script:fail++ } }

Check 'UNC 변환' ((ConvertTo-UncPath '\\nas' '/설계/A동 #1/도면.dwg') -eq '\\nas\설계\A동 #1\도면.dwg')
Check 'DAV 되돌리기' ((ConvertTo-DavPath '\\nas' '\\nas\설계\A동\도면.pdf') -eq '/설계/A동/도면.pdf')
$threw = $false; try { ConvertTo-UncPath '\\nas' '/설계/../x.dwg' } catch { $threw = $true }
Check '상위폴더 경로 거부' $threw
Check '안전한 이름' ((Get-SafeName 'Layout1: 평면/단면?') -eq 'Layout1_ 평면_단면_')

Check 'A1 1/100' ((Find-PaperScale 84100 59400).N -eq 100)
Check 'A3 1/50 세로' ((Find-PaperScale 14850 21000).Paper -eq 'A3')
Check '맞는 축척 없음' ($null -eq (Find-PaperScale 12345 6789))

$m = Select-Media @('ISO_A1_(841.00_x_594.00_MM)', 'ISO_full_bleed_A1_(841.00_x_594.00_MM)', 'ISO_full_bleed_A3_(420.00_x_297.00_MM)') 841 594 $true
Check '용지: 무여백 A1 우선' ($m.Name -eq 'ISO_full_bleed_A1_(841.00_x_594.00_MM)' -and -not $m.Rotate)
$m = Select-Media @('ISO_full_bleed_A1_(594.00_x_841.00_MM)') 841 594 $true
Check '용지: 방향 다르면 회전' ($m.Rotate)
Check '용지: 인치 이름' ([Math]::Round((Get-MediaSize 'ARCH_D_(36.00_x_24.00_Inches)').W) -eq 914)

function NewC($k, $x1, $y1, $x2, $y2, $n = "") { [pscustomobject]@{ Kind = $k; Name = $n; MinX = $x1; MinY = $y1; MaxX = $x2; MaxY = $y2 } }
# 모델에 A1 도곽 3장 (가로로 나란히, 두 번째 줄에 1장) + 안쪽 테두리 + 작은 사각형
$c = @(
  (NewC 'block' 0 0 84100 59400 '도곽'), (NewC 'rect' 1000 1000 83100 58400),
  (NewC 'block' 90000 0 174100 59400 '도곽'),
  (NewC 'block' 0 -70000 84100 -10600 '도곽'),
  (NewC 'rect' 20000 20000 21414 21000)
)
$f = @(Select-Frames $c 174100 129400)
Check '도곽 3장 찾기' ($f.Count -eq 3)
Check '순서: 위줄 왼쪽부터' ($f[0].MinX -eq 0 -and $f[0].MinY -eq 0 -and $f[1].MinX -eq 90000 -and $f[2].MinY -eq -70000)
# 블록과 사각형이 같은 자리에 겹치면 하나만
$f = @(Select-Frames @((NewC 'block' 0 0 84100 59400), (NewC 'rect' 0 0 84100 59400)) 84100 59400)
Check '겹친 후보 하나만' ($f.Count -eq 1)
# 도면 한가운데 작은 √2 사각형 하나뿐이면 도곽 아님
$f = @(Select-Frames @((NewC 'rect' 100 100 1514 1100)) 100000 100000)
Check '엉뚱한 사각형 무시' ($f.Count -eq 0)
# 여러 장을 감싸는 큰 테두리가 있어도 안쪽 도곽들을 찾는다 (3x2 격자 + 바깥 테두리)
$grid = @((NewC 'rect' (-1000) (-1000) 260000 125000))
foreach ($r in 0..1) { foreach ($cc in 0..2) { $grid += (NewC 'rect' (86000 * $cc) (61000 * $r) (86000 * $cc + 84100) (61000 * $r + 59400)) } }
$f = @(Select-Frames $grid 261000 126000)
Check '감싸는 테두리 무시, 격자 6장' ($f.Count -eq 6)
# A 계열 비율이 아니어도 같은 크기가 반복되면 도곽 (가로세로비 1.7)
$wide = @(); foreach ($cc in 0..3) { $wide += (NewC 'block' (110000 * $cc) 0 (110000 * $cc + 100000) 58800 '틀') }
$f = @(Select-Frames $wide 430000 58800)
Check '반복되는 틀 4장' ($f.Count -eq 4)
# 크기가 다른 도곽 섞임 (A1 하나 + 작은 것 3개)
$mix = @((NewC 'block' 0 0 84100 59400), (NewC 'block' 85000 0 127000 29700), (NewC 'block' 128000 0 170000 29700), (NewC 'block' 171000 0 213000 29700))
$f = @(Select-Frames $mix 213000 59400)
Check '크기 다른 도곽 4장' ($f.Count -eq 4)
# 실제 도면 비슷하게: 3열 x 8줄 도곽(76,000 x 50,000) + 작은 반복 개체 2,000개
$real = New-Object 'System.Collections.Generic.List[object]'
foreach ($r in 0..7) { foreach ($cc in 0..2) { if (-not ($r -eq 0 -and $cc -gt 0)) { $real.Add((NewC 'rect' (77000 * $cc) (-51000 * $r) (77000 * $cc + 76000) (-51000 * $r + 50000))) } } }
$rnd = New-Object Random 1
for ($i = 0; $i -lt 2000; $i++) { $x = $rnd.Next(0, 220000); $y = $rnd.Next(-400000, 40000); $real.Add((NewC 'block' $x $y ($x + 2160) ($y + 720) '창호')) }
$sw = [Diagnostics.Stopwatch]::StartNew()
$f = @(Select-Frames $real.ToArray() 230000 410000)
Check "격자 도곽 22장 ($($f.Count)장, $($sw.ElapsedMilliseconds)ms)" ($f.Count -eq 22 -and $sw.ElapsedMilliseconds -lt 5000)
Check '첫 장은 맨 위 왼쪽' ($f[0].MinX -eq 0 -and $f[0].MinY -eq 0)
Check '두 번째 줄 왼쪽부터' ($f[1].MinY -eq -51000 -and $f[1].MinX -eq 0 -and $f[2].MinX -eq 77000)
# 도곽 없이 작은 반복 개체만 있으면 도곽으로 착각하지 않는다
$f = @(Select-Frames @($real | Where-Object { $_.Kind -eq 'block' }) 230000 410000)
Check '작은 반복 개체는 도곽 아님' ($f.Count -eq 0)
# 실제 사례(외피전개도): A1 1/75 도곽 블록(63,075 x 44,550) 2열 x 8줄, 왼쪽 열엔 치수 안내 블록,
# 맨 아래 둘째 줄 도곽 안엔 비슷한 크기의 글자·지시선 블록이 들어 있다
$cl = New-Object 'System.Collections.Generic.List[object]'
foreach ($r in -1..6) { foreach ($cc in 1..2) { $cl.Add((NewC 'block' (63075 * $cc) (44550 * $r) (63075 * $cc + 63075) (44550 * $r + 44550) 'X-Sheet')) } }
foreach ($r in @(-1, 0, 1, 4, 5, 6, 7)) { $cl.Add((NewC 'block' 0 (44550 * $r) 53888 (44550 * $r + 39450) 'DIM GUIDE')) }
foreach ($y in @(95700, 140250)) { $cl.Add((NewC 'block' 7074 $y 52093 ($y + 29114) '단면지시선')) }
foreach ($x in @(67749, 130824)) { $cl.Add((NewC 'block' $x 6177 ($x + 49220) 34823 'TEXT')); $cl.Add((NewC 'block' ($x + 2400) 6600 ($x + 47419) 35714 '단면지시선')) }
$f = @(Select-Frames $cl.ToArray() 230508 401025)
Check "표준 용지 크기 도곽 우선: 16장 ($($f.Count)장)" ($f.Count -eq 16 -and @($f | Where-Object { $_.Name -ne 'X-Sheet' }).Count -eq 0)
# 출력 위치 보정: ZWCAD PDF처럼(위아래 뒤집는 cm, 자르기 길, 압축) 사각형 하나 그린 PDF를 만들어 읽는다
function New-TestPdf([string]$Path, [string]$Content, [bool]$Compress) {
  $raw = [Text.Encoding]::ASCII.GetBytes($Content)
  if ($Compress) {
    $ms = New-Object IO.MemoryStream; $ms.WriteByte(0x78); $ms.WriteByte(0x9C)
    $ds = New-Object IO.Compression.DeflateStream($ms, [IO.Compression.CompressionMode]::Compress, $true); $ds.Write($raw, 0, $raw.Length); $ds.Close()
    $data = $ms.ToArray(); $filter = '/Filter /FlateDecode '
  } else { $data = $raw; $filter = '' }
  $enc = [Text.Encoding]::GetEncoding(28591)
  $head = "%PDF-1.7`n1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj`n2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj`n3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [ 0 0 2383.937 1683.7795 ] /Contents 4 0 R >> endobj`n4 0 obj << $filter/Length $($data.Length) >>`nstream`n"
  $bytes = $enc.GetBytes($head) + $data + $enc.GetBytes("`nendstream`nendobj`ntrailer << /Root 1 0 R >>`n%%EOF`n")
  [IO.File]::WriteAllBytes($Path, $bytes)
}
# 사각형: 가운데 (1500, 900)pt, 100 x 50 pt (아래가 0인 좌표)
$probeContent = "1 0 0 1 0 1683.7795 cm`nq`n2343.816 -28.332 m`n40.14 -28.332 l`n40.14 -1655.388 l`n2343.816 -1655.388 l`nW n`n0.7087 w`nq`n1450 -808.7795 m`n1550 -808.7795 l`n1550 -758.7795 l`n1450 -758.7795 l`n1450 -808.7795 l`nS`nQ`nBT`n/F0 38 Tf`n(1 2 3 4 m) Tj`nET`nQ`n"
foreach ($cmp in @($false, $true)) {
  $pp = Join-Path ([IO.Path]::GetTempPath()) ("fdv_probe_$cmp.pdf")
  New-TestPdf $pp $probeContent $cmp
  $bb = [FdvPdf]::PathBBox($pp)
  Check "보정: PDF 사각형 위치 읽기 (압축=$cmp)" ($bb.Count -eq 6 -and [Math]::Abs($bb[2] - 1450) -lt 0.01 -and [Math]::Abs($bb[3] - 875) -lt 0.01 -and [Math]::Abs($bb[4] - 1550) -lt 0.01 -and [Math]::Abs($bb[5] - 925) -lt 0.01)
  Remove-Item $pp
}
# 사각형(모델 폭 10,000)이 100pt로 찍힘 → 1pt = 100. 종이 가운데에서 (+308, +58)pt 떨어져 찍힘
$o = Get-ProbeOffset $bb 50000 30000 10000 5000 40000 20000
Check '보정: 차이 계산' ([Math]::Abs($o.DX - (50000 - 40000 - 308.0315 * 100)) -lt 1 -and [Math]::Abs($o.DY - (30000 - 20000 - 58.11 * 100)) -lt 2)
# 보정값으로 다시 찍었다고 치면(창 가운데 = 사각형 - d) 사각형은 종이 한가운데 → 계산하면 같은 d
$cxp = $bb[0] / 2; $cyp = $bb[1] / 2
$o2 = Get-ProbeOffset @($bb[0], $bb[1], ($cxp - 50), ($cyp - 25), ($cxp + 50), ($cyp + 25)) 50000 30000 10000 5000 (50000 - $o.DX) (30000 - $o.DY)
Check '보정: 다시 재면 같은 값' ([Math]::Abs($o2.DX - $o.DX) -lt 0.5 -and [Math]::Abs($o2.DY - $o.DY) -lt 0.5)
Check '보정: 찍힌 게 없으면 null' ($null -eq (Get-ProbeOffset @(2383.9, 1683.8) 0 0 1 1 0 0))
Check '표준 크기로 결정됐음 표시' ([FdvFrames]::LastExact)
$null = @(Select-Frames $wide 430000 58800)
Check '반복 틀은 표준 크기 아님 표시' (-not [FdvFrames]::LastExact)
Check '와일드카드 글자 막기' ((Get-WildcardEscaped 'A-1#*') -eq 'A`-1`#`*')
# 실제 기록(12/12 외피전개도): 넓은 창 1차 보정에서 사각형이 1111~1128 / 446~458 pt에 찍힘, 화면 기준점(TARGET) 53765 / 288259
# 종이 크기를 못 읽은 경우(0)엔 계산하지 않아야 하고, 종이 크기가 있으면 TARGET과 같은 값이 나와야 한다
Check '보정: 종이 크기 모르면 계산 안 함' ($null -eq (Get-ProbeOffset @(0, 0, 1111, 446, 1128, 458) 31537.5 334125 12615 8910 31537.5 334125))
$o = Get-ProbeOffset @(2383.937, 1683.7795, 1111, 446, 1128, 458) 31537.5 334125 12615 8910 31537.5 334125
Check ("보정: 실제 기록으로 계산하면 TARGET과 같음 ({0:0} / {1:0})" -f $o.DX, $o.DY) ([Math]::Abs($o.DX - 53765) -lt 1500 -and [Math]::Abs($o.DY - 288259) -lt 3000)
# 실제 사례(목상고 A-201): 멀리 떨어진 개체 때문에 도면 범위가 68,130,124 x 276,449,482.
# 도곽(A3 1/400 = 168,000 x 118,800) 6장 + 다른 블록 + 엄청 큰 후보 하나
$mk = New-Object 'System.Collections.Generic.List[object]'
foreach ($i in 0..5) { $mk.Add((NewC 'block' (168000 * $i) 0 (168000 * $i + 168000) 118800 'XR-FORM')) }
$mk.Add((NewC 'block' 10000 5000 587972 163705 'XR_PLAN')); $mk.Add((NewC 'block' 20000 3000 130437 115917 'XR-NOTE')); $mk.Add((NewC 'block' 500 500 6100 5100 '표'))
$mk.Add((NewC 'block' (-100000000) (-200000000) 119590416 81389506 '현황base'))
$f = @(Select-Frames $mk.ToArray() 68130124 276449482)
Check '떨어진 개체로 범위가 크면 그대로는 도곽 못 찾음' ($f.Count -eq 0)
$r = Get-RobustExtents $mk.ToArray() 68130124 276449482
Check ("범위 다시 잡기 ({0:N0} x {1:N0}, 뺀 것 {2}개)" -f $r.W, $r.H, $r.Outliers.Count) ($r.Changed -and $r.Outliers.Count -eq 1 -and $r.W -lt 1100000)
$f = @(Select-Frames @($mk | Where-Object { $r.Outliers -notcontains $_ }) $r.W $r.H)
Check "다시 잡은 범위로 도곽 6장 ($($f.Count)장)" ($f.Count -eq 6)
# 실제 사례(목상고 A-081 실내재료마감표): 위 줄 표준 도곽(A3 1/10 = 4,200 x 2,970) 3장 + 아래 줄 바깥 틀 없는 상세도 3장(3,548 x 2,745)
# 멀리 떨어진 개체 때문에 도면 범위가 32,738 x 22,357 → 도곽들이 범위의 10%를 못 덮어 0장이 되던 문제
$mm = New-Object 'System.Collections.Generic.List[object]'
foreach ($i in 0..2) { $mm.Add((NewC 'block' (4200 * $i) 6000 (4200 * $i + 4200) 8970 'FORM')) }
foreach ($i in 0..2) { $mm.Add((NewC 'rect' (4200 * $i + 300) 1000 (4200 * $i + 3848) 3745 '')) }
$mm.Add((NewC 'rect' 2000 7000 3200 7800 '')); $mm.Add((NewC 'block' 25000 -12000 32738 -5000 '먼곳'))
$f = @(Select-Frames $mm.ToArray() 32738 22357)
Check "표준 도곽 + 비슷한 크기로 반복되는 장 6장 ($($f.Count)장)" ($f.Count -eq 6 -and [FdvFrames]::LastExact)
Check '읽는 순서: 위 줄 먼저' ($f[0].MinY -eq 6000 -and $f[3].MinY -eq 1000)
$r2 = Get-RobustExtents $c 174100 129400
Check '정상 도면은 범위 그대로' (-not $r2.Changed)
Check '사각형 폴리선' (Test-RectCoords @(0,0, 10,0, 10,7, 0,7))
Check '사다리꼴 아님' (-not (Test-RectCoords @(0,0, 10,0, 9,7, 0,7)))

# 외부참조 찾기
$root = Join-Path ([IO.Path]::GetTempPath()) ("xr" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path (Join-Path $root '공유/프로젝트/도면') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $root '공유/프로젝트/공통') -Force | Out-Null
Set-Content -LiteralPath (Join-Path $root '공유/프로젝트/공통/도곽.dwg') 'x'
$dwgDir = Join-Path $root '공유/프로젝트/도면'
$hit = Find-XrefFile 'Z:\옛날PC\양식\도곽.dwg' $dwgDir (Join-Path $root '공유')
Check '외부참조: 다른 PC 경로여도 이름으로 찾기' ($hit -and $hit.EndsWith('도곽.dwg'))
$hit = Find-XrefFile '../공통/도곽.dwg' $dwgDir (Join-Path $root '공유')
Check '외부참조: 상대경로' ($hit -and $hit.EndsWith('도곽.dwg'))
New-Item -ItemType Directory -Path (Join-Path $root '공유/a/b/c/d') -Force | Out-Null
Set-Content -LiteralPath (Join-Path $root '공유/먼곳.dwg') 'x'
Check '외부참조: 위로 2단계까지만 찾기' ($null -eq (Find-XrefFile '먼곳.dwg' (Join-Path $root '공유/a/b/c/d') (Join-Path $root '공유')))
Check '외부참조: 없으면 null' ($null -eq (Find-XrefFile '없는파일.dwg' $dwgDir (Join-Path $root '공유')))
Set-Content -LiteralPath (Join-Path $dwgDir 'whgtxt.shx') 'x'
Check '글꼴: 도면 폴더에 있음' (Test-FontAvailable 'whgtxt.shx' @($dwgDir))
Check '글꼴: 확장자 없이 적힌 이름' (Test-FontAvailable 'whgtxt' @('', $dwgDir))
Check '글꼴: 없음' (-not (Test-FontAvailable 'hgtxt.shx' @($dwgDir)))
Check '글꼴: 빈 이름은 문제없음' (Test-FontAvailable '' @())
Remove-Item -Recurse -Force $root

if ($fail -gt 0) { Write-Host "$fail 실패"; exit 1 } else { Write-Host '모두 통과' }
