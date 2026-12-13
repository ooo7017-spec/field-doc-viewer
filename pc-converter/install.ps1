# 현장 문서 PDF 변환기 설치 (사무실 PC, ZWCAD 설치된 윈도우)
param([switch]$Uninstall, [switch]$Status, [switch]$Stop, [switch]$Test)
$ErrorActionPreference = 'Stop'
$Src = Split-Path -Parent $MyInvocation.MyCommand.Path
$Dst = Join-Path $env:LOCALAPPDATA 'FieldDocConverter'
$Startup = [Environment]::GetFolderPath('Startup')
$Lnk = Join-Path $Startup '현장문서 PDF 변환기.lnk'
$QpdfUrl = 'https://github.com/qpdf/qpdf/releases/download/v12.2.0/qpdf-12.2.0-msvc64.zip'
$QpdfSha = '7cf812816e7d688e6d782fb7c060ee18613e6366568f6de4819bfa7db7a05cbc'

function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Stop-Watcher {
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*FieldDocConverter*watcher.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
function Start-Watcher {
  Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + (Join-Path $Dst 'watcher.ps1') + '"'))
}

if ($Status) {
  $running = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*FieldDocConverter*watcher.ps1*' })
  if ($running.Count -gt 0) { Say '변환기: 실행 중 ✅' 'Green' } else { Say '변환기: 꺼져 있음 ❌  (1_설치.bat을 다시 실행하거나 PC를 다시 켜면 켜져요)' 'Red' }
  $log = Join-Path $Dst 'log.txt'
  if (Test-Path $log) {
    Say "`n최근 기록:"; Get-Content -LiteralPath $log -Encoding UTF8 -Tail 30
    Say "`n전체 기록을 메모장으로 열어요. 마지막 변환 부분을 복사해서 보내 주세요."
    Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $log + '"')
  } else { Say '아직 기록이 없어요.' }
  return
}
if ($Test) {
  # 설치는 건드리지 않고, 이 폴더(압축 푼 곳)의 변환기로 도면 여러 개를 시험 변환한다.
  # 결과는 바탕화면 '변환시험' 폴더에 만들고 NAS의 PDF는 바꾸지 않는다.
  Say '=== 도면 출력 시험 ===' 'Cyan'
  Say '설치된 변환기는 그대로 두고, 고른 도면들을 바탕화면 [변환시험] 폴더에 PDF로 만들어요.'
  Add-Type -AssemblyName System.Windows.Forms
  $dlg = New-Object Windows.Forms.OpenFileDialog
  $dlg.Filter = 'DWG 도면 (*.dwg)|*.dwg'
  $dlg.Title = '시험할 도면 고르기 (Ctrl이나 Shift로 여러 개 고를 수 있어요)'
  $dlg.Multiselect = $true
  if ($dlg.ShowDialog() -ne 'OK') { Say '고른 도면이 없어서 끝낼게요.'; return }
  $outDir = Join-Path ([Environment]::GetFolderPath('Desktop')) '변환시험'
  New-Item -ItemType Directory -Path $outDir -Force | Out-Null
  $conv = Join-Path $Src 'convert-one.ps1'
  $files = @($dlg.FileNames)
  $rows = @()
  $n = 0
  foreach ($f in $files) {
    $n++
    $name = [IO.Path]::GetFileNameWithoutExtension($f)
    $out = Join-Path $outDir ($name + '.pdf')
    $res = Join-Path $outDir ($name + '.result.json')
    Remove-Item -LiteralPath $out, $res -Force -ErrorAction SilentlyContinue
    Say ''
    Say "[$n/$($files.Count)] $name" 'Cyan'
    $t0 = Get-Date
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $conv -Dwg $f -OutPdf $out -ResultFile $res
    $sec = [int]((Get-Date) - $t0).TotalSeconds
    $pages = 0; $msg = ''; $ok = $false
    try {
      $r = Get-Content -LiteralPath $res -Raw -Encoding UTF8 | ConvertFrom-Json
      $ok = ($r.status -eq 'ok'); $pages = [int]$r.pages; $msg = [string]$r.message
    } catch { $msg = '결과를 읽지 못했어요' }
    Remove-Item -LiteralPath $res -Force -ErrorAction SilentlyContinue
    $rows += [pscustomobject]@{ 도면 = $name; 결과 = $(if ($ok) { '성공' } else { '실패' }); 페이지 = $pages; 걸린시간 = "${sec}초"; 메모 = $msg }
  }
  Say ''
  Say '=== 시험 결과 ===' 'Cyan'
  $rows | Format-Table -AutoSize -Wrap | Out-String -Width 200 | Write-Host
  $sum = Join-Path $outDir ('시험결과_' + (Get-Date -Format 'MMdd_HHmm') + '.txt')
  $rows | Format-Table -AutoSize -Wrap | Out-String -Width 200 | Set-Content -LiteralPath $sum -Encoding UTF8
  Say "PDF와 결과표는 바탕화면 [변환시험] 폴더에 있어요. 자세한 기록: $(Join-Path $Src 'log.txt')"
  Invoke-Item -LiteralPath $outDir
  return
}
if ($Stop) { Stop-Watcher; Say '변환기를 껐어요. PC를 다시 켜면 다시 켜져요.' 'Yellow'; return }
if ($Uninstall) {
  Stop-Watcher
  Remove-Item -LiteralPath $Lnk -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $Dst -Recurse -Force -ErrorAction SilentlyContinue
  Say '변환기를 지웠어요.' 'Yellow'
  return
}

Say '=== 현장 문서 PDF 변환기 설치 ===' 'Cyan'
Say '앱에서 도면(DWG)을 누르면 이 PC의 ZWCAD가 PDF를 만들어 NAS에 저장해요.'
Say ''

# 1) ZWCAD 확인
Say '[1/6] ZWCAD 확인'
$ids = @(Get-ChildItem -Path 'Registry::HKEY_CLASSES_ROOT' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like 'ZWCAD.Application*' } | ForEach-Object { $_.PSChildName })
if ($ids.Count -gt 0) { Say ('   찾았어요: ' + ($ids -join ', ')) 'Green' }
else {
  Say '   ZWCAD를 찾지 못했어요. ZWCAD가 설치된 PC에서 실행해 주세요.' 'Red'
  if ((Read-Host '   그래도 계속할까요? (Y/N)') -notmatch '^[Yy]') { return }
}

# 2) 파일 복사
Say '[2/6] 프로그램 복사'
Stop-Watcher
New-Item -ItemType Directory -Path $Dst -Force | Out-Null
foreach ($f in @('lib.ps1', 'convert-one.ps1', 'watcher.ps1', 'install.ps1', 'dialog-watch.ps1', 'fdv_gray.ctb')) {
  Copy-Item -LiteralPath (Join-Path $Src $f) -Destination (Join-Path $Dst $f) -Force
}
Say "   $Dst" 'Green'

# 3) NAS 주소
Say '[3/6] NAS 연결 확인'
$defaultNas = '\\ecodaoom_nas'
$cfgPath = Join-Path $Dst 'config.json'
if (Test-Path $cfgPath) { try { $defaultNas = (Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json).nas } catch {} }
$shares = @()
while ($true) {
  $nas = Read-Host "   NAS 주소를 입력하세요 [엔터 = $defaultNas]"
  if ([string]::IsNullOrWhiteSpace($nas)) { $nas = $defaultNas }
  $nas = $nas.Trim().TrimEnd('\')
  if (-not $nas.StartsWith('\\')) { $nas = '\\' + $nas.TrimStart('\') }
  $out = & net view $nas 2>&1
  $shares = @()
  foreach ($line in $out) {
    $m = [regex]::Match([string]$line, '^(\S.*?)\s{2,}(Disk|디스크)\b')
    if ($m.Success) { $shares += $m.Groups[1].Value.Trim() }
  }
  if ($shares.Count -gt 0) { Say ('   공유 폴더: ' + ($shares -join ', ')) 'Green'; break }
  Say '   NAS 공유 폴더를 읽지 못했어요.' 'Red'
  Say '   → 파일 탐색기 주소창에 NAS 주소(예: \\ecodaoom_nas 또는 \\192.168.0.10)를 넣어 한 번 열고,'
  Say '     로그인 창이 나오면 "자격 증명 기억"에 체크한 뒤 로그인하세요. 그다음 다시 입력해 주세요.'
  Say '   (NAS 이름 대신 내부 IP 주소를 넣어도 돼요. DSM 제어판 > 네트워크에서 확인)'
}
# 변환 요청 폴더 (앱과 같은 곳을 봐야 한다)
$queueParent = ''; $appPath = ''
if (Test-Path $cfgPath) { try { $queueParent = [string](Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json).queueParent } catch {} }
Say '   변환 요청 폴더: 앱이 변환 요청을 남기는 곳이에요.'
$ans = Read-Host ("   위치를 입력하세요 (예: Z:\자료) [엔터 = " + $(if ($queueParent) { $queueParent } else { '각 공유 폴더 맨 위' }) + ']')
if (-not [string]::IsNullOrWhiteSpace($ans)) { $queueParent = $ans.Trim().TrimEnd('\') }
if ($queueParent) {
  # Z:\자료 같은 드라이브 경로는 NAS 주소(\\NAS\공유\자료)로 바꿔 둔다 (변환기는 드라이브 연결 전에 켜질 수 있음)
  if ($queueParent -match '^([A-Za-z]):(.*)$') {
    $letter = $Matches[1] + ':'; $rest = $Matches[2]
    $disk = Get-CimInstance Win32_LogicalDisk -Filter ("DeviceID='" + $letter + "'") -ErrorAction SilentlyContinue
    if ($disk -and $disk.ProviderName) { $queueParent = $disk.ProviderName.TrimEnd('\') + $rest }
  }
  if (-not (Test-Path -LiteralPath $queueParent)) { Say "   $queueParent 폴더를 찾지 못했어요. 경로를 확인해 주세요." 'Red' }
  else {
    $q = Join-Path $queueParent '.현장문서_PDF요청'
    New-Item -ItemType Directory -Path $q -Force | Out-Null
    try { $it = Get-Item -LiteralPath $q -Force; $it.Attributes = $it.Attributes -bor [IO.FileAttributes]::Hidden } catch {}
    $m = [regex]::Match($queueParent, '^\\\\[^\\]+(\\.*)$')
    if ($m.Success) { $appPath = $m.Groups[1].Value -replace '\\', '/' }
    Say "   요청 폴더: $q" 'Green'
    if ($appPath) { Say "   ★ 앱의 NAS 설정 > '도면 PDF 변환 요청 폴더'에 이렇게 넣으세요:  $appPath" 'Cyan' }
  }
}
$cfg = [ordered]@{ nas = $nas; shares = @(); queueParent = $queueParent; visible = $false; timeoutMinutes = 10 }
$cfg | ConvertTo-Json | ForEach-Object { [IO.File]::WriteAllText($cfgPath, $_, (New-Object Text.UTF8Encoding $false)) }

# 4) 여러 페이지 합치기 도구 (qpdf, 무료)
Say '[4/6] PDF 합치기 도구(qpdf) 받기'
$qdir = Join-Path $Dst 'qpdf'
if (Test-Path (Join-Path $qdir 'qpdf.exe')) { Say '   이미 있어요' 'Green' }
else {
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $zip = Join-Path $env:TEMP 'qpdf_fdv.zip'
    Invoke-WebRequest -Uri $QpdfUrl -OutFile $zip -UseBasicParsing
    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLower() -ne $QpdfSha) { throw '파일 확인값이 맞지 않아요' }
    $ex = Join-Path $env:TEMP 'qpdf_fdv'
    Remove-Item -LiteralPath $ex -Recurse -Force -ErrorAction SilentlyContinue
    Expand-Archive -LiteralPath $zip -DestinationPath $ex -Force
    New-Item -ItemType Directory -Path $qdir -Force | Out-Null
    Copy-Item -Path (Join-Path (Get-ChildItem $ex -Directory | Select-Object -First 1).FullName 'bin\*') -Destination $qdir -Force
    Say '   받았어요' 'Green'
  } catch {
    Say "   받지 못했어요 ($_). 여러 장짜리 도면은 페이지별 PDF로 따로 저장돼요." 'Yellow'
  }
}

# 5) PC 켤 때 자동 실행
Say '[5/6] PC를 켜면 자동으로 실행되게 등록'
$sh = New-Object -ComObject WScript.Shell
$s = $sh.CreateShortcut($Lnk)
$s.TargetPath = 'powershell.exe'
$s.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $Dst 'watcher.ps1') + '"'
$s.WindowStyle = 7
$s.Save()
Start-Watcher
Say '   등록하고 지금 켰어요' 'Green'
Say '   ※ PC가 절전 모드로 들어가면 변환이 안 돼요. 퇴근할 때 PC를 끄지 말고 잠금(윈도우키+L)만 해 주세요.' 'Yellow'
if ((Read-Host '   전원 연결 시 절전 모드를 끌까요? (Y/N)') -match '^[Yy]') {
  & powercfg /change standby-timeout-ac 0
  & powercfg /change hibernate-timeout-ac 0
  Say '   절전 모드를 껐어요 (화면 꺼짐은 그대로)' 'Green'
}

# 6) 시험 변환
Say '[6/6] 시험 변환'
if ((Read-Host '   도면 하나로 시험해 볼까요? (Y/N)') -match '^[Yy]') {
  Add-Type -AssemblyName System.Windows.Forms
  $dlg = New-Object Windows.Forms.OpenFileDialog
  $dlg.Filter = 'DWG 도면 (*.dwg)|*.dwg'
  $dlg.Title = '시험할 도면 고르기 (NAS에 있는 도면 권장)'
  if ($dlg.ShowDialog() -eq 'OK') {
    $out = Join-Path ([Environment]::GetFolderPath('Desktop')) ('변환시험_' + [IO.Path]::GetFileNameWithoutExtension($dlg.FileName) + '.pdf')
    Say '   ZWCAD로 변환하는 중이에요 (화면에 ZWCAD가 잠깐 보여요)...'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Dst 'convert-one.ps1') -Dwg $dlg.FileName -OutPdf $out -Visible
    if (Test-Path -LiteralPath $out) { Say "   성공! 바탕화면에 만들었어요: $out" 'Green'; Invoke-Item -LiteralPath $out }
    else { Say '   실패했어요. 위 기록을 캡처해서 보내 주세요.' 'Red' }
  }
}
Say ''
Say '설치가 끝났어요. 이제 앱에서 도면(DWG)을 누르면 [PDF로 변환]이 나와요.' 'Cyan'
