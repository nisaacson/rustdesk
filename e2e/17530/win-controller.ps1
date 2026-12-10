# Issue 17530 e2e, Windows controlling side. For each build (master, then the fix) it opens a map-mode
# session to the macOS host and types, as the report does:
#   su3 Return                 (Caps Lock off: Zhuyin types 你)
#   Caps Lock, aaa1bbb2ccc-d/e (Caps Lock on: Zhuyin should pass every key through as English)
#   Caps Lock, 284 Return      (Caps Lock off again: Zhuyin types 大)
#   Return                     (a new line, so each build's text is one line on the host)
param([string]$Builds, [string]$Secret, [string]$Out)
$ErrorActionPreference = 'Stop'
$lines = [IO.File]::ReadAllLines($Secret)
$IP = $lines[0]; $KEY = $lines[1]; $ID = $lines[2]; $PW = $lines[3]
New-Item -ItemType Directory -Force $Out | Out-Null

function Log([string]$m) {
  $l = "$((Get-Date).ToUniversalTime().ToString('HH:mm:ss.fff')) $m"
  Add-Content -LiteralPath (Join-Path $Out 'timeline.txt') -Value $l
  Write-Host $l
}

Add-Type -AssemblyName System.Drawing, System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class E2E {
  [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Explicit)] struct UNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
  [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public UNION u; }
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] static extern uint SendInput(uint n, INPUT[] inputs, int size);
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern short GetKeyState(int vk);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr p);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);

  public static string Title(IntPtr h) { var sb = new StringBuilder(512); GetWindowText(h, sb, 512); return sb.ToString(); }
  public static IntPtr[] Windows(uint[] pids) {
    var set = new HashSet<uint>(pids);
    var list = new List<IntPtr>();
    EnumWindows((h, p) => {
      uint pid;
      GetWindowThreadProcessId(h, out pid);
      if (set.Contains(pid) && IsWindowVisible(h)) list.Add(h);
      return true;
    }, IntPtr.Zero);
    return list.ToArray();
  }
  public static void Key(ushort scan, bool up) {
    var i = new INPUT[1];
    i[0].type = 1;
    i[0].u.ki.wScan = scan;
    i[0].u.ki.dwFlags = (uint)(0x0008 | (up ? 0x0002 : 0));
    SendInput(1, i, Marshal.SizeOf(typeof(INPUT)));
  }
  public static void Click(int x, int y) {
    SetCursorPos(x, y);
    var i = new INPUT[2];
    i[0].type = 0; i[0].u.mi.dwFlags = 0x0002;
    i[1].type = 0; i[1].u.mi.dwFlags = 0x0004;
    SendInput(2, i, Marshal.SizeOf(typeof(INPUT)));
  }
  public static bool CapsOn() { return (GetKeyState(0x14) & 1) != 0; }
}
'@

$SC = @{ 'a' = 0x1E; 'b' = 0x30; 'c' = 0x2E; 'd' = 0x20; 'e' = 0x12; 's' = 0x1F; 'u' = 0x16
         '1' = 0x02; '2' = 0x03; '3' = 0x04; '4' = 0x05; '8' = 0x09; '-' = 0x0C; '/' = 0x35 }
$RETURN = 0x1C
$CAPS = 0x3A

function Tap([int]$sc) {
  [E2E]::Key($sc, $false); Start-Sleep -Milliseconds 60
  [E2E]::Key($sc, $true); Start-Sleep -Milliseconds 300
}
function Send-Text([string]$s) { foreach ($ch in $s.ToCharArray()) { Tap $SC[[string]$ch] } }
function Toggle-Caps {
  Tap $CAPS; Start-Sleep -Milliseconds 300
  Log "   Caps Lock on the controller: $([E2E]::CapsOn())"
}
function Shot([string]$name) {
  $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
  $g = [Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
  $bmp.Save((Join-Path $Out "$name.png"))
  $g.Dispose(); $bmp.Dispose()
}
function Write-Utf8([string]$path, [string]$text) {
  [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false))
}
function Stop-RustDesk {
  Get-Process rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep 3
}

$root = Join-Path $env:APPDATA 'RustDesk'
function Reset-Config {
  Stop-RustDesk
  Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
  $cfg = Join-Path $root 'config'
  New-Item -ItemType Directory -Force $cfg | Out-Null
  Write-Utf8 (Join-Path $cfg 'RustDesk2.toml') ("[options]`ncustom-rendezvous-server = '${IP}:31116'`nrelay-server = '${IP}:31117'`nkey = '$KEY'`nenable-lan-discovery = 'N'`nenable-check-update = 'N'`n")
  Write-Utf8 (Join-Path $cfg 'RustDesk_default.toml') "[options]`nkeyboard_mode = 'map'`n"
}
function Wait-FirstFrame {
  for ($i = 0; $i -lt 120; $i++) {
    $hit = Get-ChildItem -LiteralPath $root -Recurse -Filter '*.log' -ErrorAction SilentlyContinue |
      Select-String -SimpleMatch 'Received first video frame' -List
    if ($hit) { return $true }
    Start-Sleep 1
  }
  return $false
}

function Run-Build([string]$variant) {
  Reset-Config
  $exe = Join-Path $Builds "rustdesk-windows-x86_64-$variant\rustdesk.exe"
  Log "== $variant`: connect"
  Start-Process -FilePath $exe -ArgumentList @('--connect', $ID, '--password', $PW) | Out-Null
  Log "   first video frame: $(Wait-FirstFrame)"
  Start-Sleep 5

  $pids = @(Get-Process rustdesk -ErrorAction SilentlyContinue | ForEach-Object { [uint32]$_.Id })
  $best = [IntPtr]::Zero; $area = 0; $rect = $null
  foreach ($h in [E2E]::Windows($pids)) {
    $r = New-Object E2E+RECT
    [void][E2E]::GetWindowRect($h, [ref]$r)
    $a = ($r.R - $r.L) * ($r.B - $r.T)
    Log "   window '$([E2E]::Title($h))' at $($r.L),$($r.T) size $($r.R - $r.L)x$($r.B - $r.T)"
    if ($a -gt $area) { $area = $a; $best = $h; $rect = $r }
  }
  if ($best -eq [IntPtr]::Zero) { throw "no session window" }
  [void][E2E]::SetForegroundWindow($best)
  Start-Sleep 1
  [E2E]::Click([int](($rect.L + $rect.R) / 2), [int](($rect.T + $rect.B) / 2))
  Start-Sleep 2
  Log "   session window in front: $([E2E]::GetForegroundWindow() -eq $best)"
  Shot "$variant-1-connected"

  if ([E2E]::CapsOn()) { Toggle-Caps }
  Log "   su3 Return"
  Send-Text 'su3'; Tap $RETURN
  Toggle-Caps
  Log "   aaa1bbb2ccc-d/e"
  Send-Text 'aaa1bbb2ccc-d/e'
  Toggle-Caps
  Log "   284 Return Return"
  Send-Text '284'; Tap $RETURN; Tap $RETURN
  Start-Sleep 3
  Shot "$variant-2-typed"

  Stop-RustDesk
  Copy-Item -LiteralPath (Join-Path $root 'log') -Destination (Join-Path $Out "$variant-log") -Recurse -Force -ErrorAction SilentlyContinue
  Log "== $variant`: done"
}

foreach ($variant in 'base', 'pr') {
  try { Run-Build $variant } catch { Log "!! $variant failed: $_" }
  # The host restarts its server after each session; give it time to register again.
  Start-Sleep 60
}
