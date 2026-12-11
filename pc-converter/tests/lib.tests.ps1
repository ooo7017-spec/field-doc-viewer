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
Check '외부참조: 없으면 null' ($null -eq (Find-XrefFile '없는파일.dwg' $dwgDir (Join-Path $root '공유')))
Set-Content -LiteralPath (Join-Path $dwgDir 'whgtxt.shx') 'x'
Check '글꼴: 도면 폴더에 있음' (Test-FontAvailable 'whgtxt.shx' @($dwgDir))
Check '글꼴: 확장자 없이 적힌 이름' (Test-FontAvailable 'whgtxt' @('', $dwgDir))
Check '글꼴: 없음' (-not (Test-FontAvailable 'hgtxt.shx' @($dwgDir)))
Check '글꼴: 빈 이름은 문제없음' (Test-FontAvailable '' @())
Remove-Item -Recurse -Force $root

if ($fail -gt 0) { Write-Host "$fail 실패"; exit 1 } else { Write-Host '모두 통과' }
