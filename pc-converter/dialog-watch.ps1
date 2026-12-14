# ZWCAD 확인 창 자동 처리 (변환 중에만 따로 실행)
# 글꼴 없음·프록시 개체·외부참조 알림처럼 도면을 열 때 뜨는 창이 변환을 멈추지 않도록,
# ZWCAD가 띄운 표준 대화상자를 찾아 제목과 내용을 기록하고 기본 단추(엔터)를 눌러 닫는다.
param([string]$Pids, [string]$LogFile, [string]$StopFlag, [int]$MaxMinutes = 15, [string]$StepFile = '', [int]$ParentPid = 0)
Add-Type -TypeDefinition @'
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class FdvDlg {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc f, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  static string Cls(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
  static string Txt(IntPtr h) { var s = new StringBuilder(1024); GetWindowText(h, s, 1024); return s.ToString(); }
  public static List<string> CloseDialogs(uint[] pids) {
    var found = new List<IntPtr>();
    EnumWindows((h, l) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (Array.IndexOf(pids, pid) >= 0 && IsWindowVisible(h) && Cls(h) == "#32770") found.Add(h);
      return true;
    }, IntPtr.Zero);
    var log = new List<string>();
    foreach (var h in found) {
      var parts = new List<string>();
      EnumChildWindows(h, (c, l) => { var t = Txt(c); if (t.Length > 0 && IsWindowVisible(c)) parts.Add(t.Replace("\r", " ").Replace("\n", " ")); return true; }, IntPtr.Zero);
      string all = Txt(h) + " " + string.Join(" ", parts);
      // 출력 진행 창은 건드리지 않는다 (기본 단추가 '시트 취소'라서 누르면 출력이 망가진다)
      if (all.Contains("진행") || all.Contains("게시") || all.IndexOf("progress", StringComparison.OrdinalIgnoreCase) >= 0 || all.IndexOf("publish", StringComparison.OrdinalIgnoreCase) >= 0) continue;
      long def = SendMessage(h, 0x0400, IntPtr.Zero, IntPtr.Zero).ToInt64();   // DM_GETDEFID
      int id = ((def >> 16) & 0xFFFF) == 0x534B ? (int)(def & 0xFFFF) : 1;     // 기본 단추, 없으면 확인(IDOK)
      log.Add("[" + Txt(h) + "] " + string.Join(" | ", parts) + "  -> 단추 " + id);
      PostMessage(h, 0x0111, (IntPtr)id, IntPtr.Zero);                         // WM_COMMAND
    }
    return log;
  }
  // 멈춘 ZWCAD 풀기: ZWCAD의 모든 창(안쪽 창 포함)에 ESC 키를 보낸다. 명령 입력 대기를 취소시킨다.
  public static int SendEsc(uint[] pids) {
    var tops = new List<IntPtr>();
    EnumWindows((h, l) => { uint pid; GetWindowThreadProcessId(h, out pid); if (Array.IndexOf(pids, pid) >= 0) tops.Add(h); return true; }, IntPtr.Zero);
    int n = 0;
    foreach (var t in tops) {
      var all = new List<IntPtr>(); all.Add(t);
      EnumChildWindows(t, (c, l) => { all.Add(c); return true; }, IntPtr.Zero);
      foreach (var h in all) {
        if (Cls(h) == "#32770") continue;
        PostMessage(h, 0x0100, (IntPtr)0x1B, (IntPtr)0x00010001);          // WM_KEYDOWN ESC
        PostMessage(h, 0x0102, (IntPtr)0x1B, (IntPtr)0x00010001);          // WM_CHAR ESC
        PostMessage(h, 0x0101, (IntPtr)0x1B, unchecked((IntPtr)0xC0010001)); // WM_KEYUP ESC
        n++;
      }
    }
    return n;
  }
}
'@
$end = (Get-Date).AddMinutes($MaxMinutes)
$lastPoke = Get-Date '2000-01-01'
$upids = [uint32[]]@($Pids -split '[,; ]+' | Where-Object { $_ } | ForEach-Object { [uint32]$_ })
while ((Get-Date) -lt $end -and -not (Test-Path -LiteralPath $StopFlag)) {
  # 변환이 끝났거나 중간에 꺼졌으면(멈춤 신호를 못 남김) 같이 끝낸다.
  # 안 그러면 다음 변환 중에도 ESC를 보내 방해한다.
  if ($ParentPid -gt 0 -and -not (Get-Process -Id $ParentPid -ErrorAction SilentlyContinue)) { break }
  try {
    foreach ($line in [FdvDlg]::CloseDialogs($upids)) {
      Add-Content -LiteralPath $LogFile -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ZWCAD 확인 창 자동 처리: ' + $line) -Encoding UTF8
    }
  } catch {}
  # 한 단계가 20초 넘게 끝나지 않으면(보통 1~2초) ZWCAD가 입력을 기다리며 멈춘 것: ESC로 풀어 준다
  if ($StepFile -and (Test-Path -LiteralPath $StepFile)) {
    try {
      $fi = Get-Item -LiteralPath $StepFile
      $step = ([string](Get-Content -LiteralPath $StepFile -Raw -Encoding UTF8)).Trim()
      $age = ((Get-Date) - $fi.LastWriteTime).TotalSeconds
      if ($step -and $age -gt 20 -and ((Get-Date) - $lastPoke).TotalSeconds -gt 15) {
        $n = [FdvDlg]::SendEsc($upids)
        $lastPoke = Get-Date
        Add-Content -LiteralPath $LogFile -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ("  '{0}' 단계가 {1:0}초째 안 끝나서 ZWCAD에 ESC 보냄 (창 {2}개)" -f $step, $age, $n)) -Encoding UTF8
      }
    } catch {}
  }
  Start-Sleep -Milliseconds 1500
}
