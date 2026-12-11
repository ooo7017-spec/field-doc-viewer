# ZWCAD 확인 창 자동 처리 (변환 중에만 따로 실행)
# 글꼴 없음·프록시 개체·외부참조 알림처럼 도면을 열 때 뜨는 창이 변환을 멈추지 않도록,
# ZWCAD가 띄운 표준 대화상자를 찾아 제목과 내용을 기록하고 기본 단추(엔터)를 눌러 닫는다.
param([string]$Pids, [string]$LogFile, [string]$StopFlag, [int]$MaxMinutes = 15)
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
}
'@
$end = (Get-Date).AddMinutes($MaxMinutes)
$upids = [uint32[]]@($Pids -split '[,; ]+' | Where-Object { $_ } | ForEach-Object { [uint32]$_ })
while ((Get-Date) -lt $end -and -not (Test-Path -LiteralPath $StopFlag)) {
  try {
    foreach ($line in [FdvDlg]::CloseDialogs($upids)) {
      Add-Content -LiteralPath $LogFile -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ZWCAD 확인 창 자동 처리: ' + $line) -Encoding UTF8
    }
  } catch {}
  Start-Sleep -Milliseconds 1500
}
