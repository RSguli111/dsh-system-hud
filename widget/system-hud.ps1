# ============================================================
#  系统监控 HUD · 桌面组件（多窗口 + 亚克力）
#  三张独立卡片：电量 / 设备 / DSH 会话
#  右侧常驻一条细条，鼠标靠近展开，移开自动收起
# ============================================================
$ErrorActionPreference = 'Stop'

trap {
    try {
        $log = Join-Path $env:USERPROFILE '.dsh\system-hud\widget.log'
        $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] 未捕获错误: ' + $_.Exception.Message + ' @line ' + $_.InvocationInfo.ScriptLineNumber
        [System.IO.File]::AppendAllText($log, $line + "`r`n", [System.Text.UTF8Encoding]::new($false))
    } catch { }
    exit 1
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing

Add-Type @'
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class HudDpi {
    [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int value);
}

public class HudDev {
    public string Kind;
    public string InstanceId;
    public string Name;
    public string BusDesc;
    public int Battery = -1;
}

public static class HudPnp {
    [StructLayout(LayoutKind.Sequential)]
    struct SP_DEVINFO_DATA { public uint cbSize; public Guid ClassGuid; public uint DevInst; public IntPtr Reserved; }
    [StructLayout(LayoutKind.Sequential)]
    struct DEVPROPKEY { public Guid fmtid; public uint pid; }

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr SetupDiGetClassDevs(ref Guid ClassGuid, IntPtr Enumerator, IntPtr hwndParent, uint Flags);
    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true, EntryPoint = "SetupDiGetClassDevsW")]
    static extern IntPtr SetupDiGetClassDevsAll(IntPtr ClassGuid, IntPtr Enumerator, IntPtr hwndParent, uint Flags);
    [DllImport("setupapi.dll", SetLastError = true)]
    static extern bool SetupDiEnumDeviceInfo(IntPtr DeviceInfoSet, uint MemberIndex, ref SP_DEVINFO_DATA DeviceInfoData);
    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool SetupDiGetDeviceInstanceId(IntPtr DeviceInfoSet, ref SP_DEVINFO_DATA DeviceInfoData, StringBuilder DeviceInstanceId, uint DeviceInstanceIdSize, out uint RequiredSize);
    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool SetupDiGetDeviceProperty(IntPtr DeviceInfoSet, ref SP_DEVINFO_DATA DeviceInfoData, ref DEVPROPKEY PropertyKey, out uint PropertyType, byte[] PropertyBuffer, uint PropertyBufferSize, out uint RequiredSize, uint Flags);
    [DllImport("setupapi.dll", SetLastError = true)]
    static extern bool SetupDiDestroyDeviceInfoList(IntPtr DeviceInfoSet);

    static readonly Guid BtClass = new Guid("e0cbf06c-cd8b-4647-bb8a-263b43f0f974");
    static readonly Guid UsbClass = new Guid("36fc9e60-c465-11cf-8056-444553540000");
    static readonly DEVPROPKEY K_FRIENDLY = new DEVPROPKEY { fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), pid = 14 };
    static readonly DEVPROPKEY K_DESC = new DEVPROPKEY { fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), pid = 2 };
    static readonly DEVPROPKEY K_BUSDESC = new DEVPROPKEY { fmtid = new Guid("540b947e-8b40-45bc-a8a2-6a0b894cbda2"), pid = 4 };
    static readonly DEVPROPKEY K_BTBAT = new DEVPROPKEY { fmtid = new Guid("104ea319-6ee2-4701-bd47-8ddbf425bbe5"), pid = 2 };

    static string Text(IntPtr set, ref SP_DEVINFO_DATA data, DEVPROPKEY key) {
        byte[] buf = new byte[4096];
        uint type, need;
        DEVPROPKEY k = key;
        if (!SetupDiGetDeviceProperty(set, ref data, ref k, out type, buf, (uint)buf.Length, out need, 0)) return null;
        if (type == 0x12 && need >= 2 && need <= (uint)buf.Length) {
            int chars = ((int)need - 2) / 2;
            return Encoding.Unicode.GetString(buf, 0, chars * 2);
        }
        return null;
    }

    static int Battery(IntPtr set, ref SP_DEVINFO_DATA data) {
        byte[] buf = new byte[64];
        uint type, need;
        DEVPROPKEY k = K_BTBAT;
        if (!SetupDiGetDeviceProperty(set, ref data, ref k, out type, buf, (uint)buf.Length, out need, 0)) return -1;
        if (type == 3) return buf[0];
        if (type == 7) return (int)BitConverter.ToUInt32(buf, 0);
        return -1;
    }

    static List<HudDev> List(Guid cls, string kind) {
        var list = new List<HudDev>();
        IntPtr set = SetupDiGetClassDevs(ref cls, IntPtr.Zero, IntPtr.Zero, 2);
        if (set == IntPtr.Zero || set == new IntPtr(-1)) return list;
        try {
            var data = new SP_DEVINFO_DATA();
            data.cbSize = (uint)Marshal.SizeOf(data);
            uint index = 0;
            while (SetupDiEnumDeviceInfo(set, index, ref data)) {
                index++;
                var sb = new StringBuilder(1024);
                uint req;
                if (!SetupDiGetDeviceInstanceId(set, ref data, sb, 1024, out req)) continue;
                var dev = new HudDev();
                dev.Kind = kind;
                dev.InstanceId = sb.ToString();
                dev.Name = Text(set, ref data, K_FRIENDLY);
                if (dev.Name == null) dev.Name = Text(set, ref data, K_DESC);
                dev.BusDesc = Text(set, ref data, K_BUSDESC);
                if (kind == "bt") dev.Battery = Battery(set, ref data);
                list.Add(dev);
                data = new SP_DEVINFO_DATA();
                data.cbSize = (uint)Marshal.SizeOf(data);
            }
        } finally {
            SetupDiDestroyDeviceInfoList(set);
        }
        return list;
    }

    public static List<HudDev> BluetoothBatteries() {
        var list = new List<HudDev>();
        IntPtr set = SetupDiGetClassDevsAll(IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 0x06);
        if (set == IntPtr.Zero || set == new IntPtr(-1)) return list;
        try {
            var data = new SP_DEVINFO_DATA();
            data.cbSize = (uint)Marshal.SizeOf(data);
            uint index = 0;
            while (SetupDiEnumDeviceInfo(set, index, ref data)) {
                index++;
                int bat = Battery(set, ref data);
                if (bat < 0 || bat > 100) continue;
                var sb = new StringBuilder(1024);
                uint req;
                if (!SetupDiGetDeviceInstanceId(set, ref data, sb, 1024, out req)) continue;
                var dev = new HudDev();
                dev.Kind = "btbat";
                dev.InstanceId = sb.ToString();
                dev.Name = Text(set, ref data, K_FRIENDLY);
                if (dev.Name == null) dev.Name = Text(set, ref data, K_DESC);
                dev.BusDesc = Text(set, ref data, K_BUSDESC);
                dev.Battery = bat;
                list.Add(dev);
                data = new SP_DEVINFO_DATA();
                data.cbSize = (uint)Marshal.SizeOf(data);
            }
        } finally {
            SetupDiDestroyDeviceInfoList(set);
        }
        return list;
    }

    public static List<HudDev> Bluetooth() { return List(BtClass, "bt"); }
    public static List<HudDev> Usb() { return List(UsbClass, "usb"); }
}

public static class HudNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct AccentPolicy { public int AccentState; public int AccentFlags; public int GradientColor; public int AnimationId; }
    [StructLayout(LayoutKind.Sequential)]
    public struct WindowCompositionAttributeData { public int Attribute; public IntPtr Data; public int SizeOfData; }
    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }

    [DllImport("user32.dll")]
    public static extern int SetWindowCompositionAttribute(IntPtr hwnd, ref WindowCompositionAttributeData data);
    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
    [DllImport("user32.dll")]
    public static extern bool GetCursorPos(out POINT point);
    [DllImport("user32.dll")]
    public static extern IntPtr WindowFromPoint(POINT point);
    [DllImport("user32.dll")]
    public static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);
}
'@
try { [HudDpi]::SetProcessDpiAwareness(2) | Out-Null } catch { }

$script:MyPid = [System.Diagnostics.Process]::GetCurrentProcess().Id
$script:Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:DsHome = if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE '.dsh' }
$script:StateDir = Join-Path $script:DsHome 'system-hud'
$script:StatePath = Join-Path $script:StateDir 'state.json'
$script:OpenPath = Join-Path $script:StateDir 'open.json'
$script:AlivePath = Join-Path $script:StateDir 'widget.alive'
$script:LogPath = Join-Path $script:StateDir 'widget.log'
$script:LayoutPath = Join-Path $script:StateDir 'layout.json'
$script:LabelPath = Join-Path $script:StateDir 'devices.json'
$script:Exiting = $false
$script:ActiveCard = $null
$script:LastCard = 'battery'
$script:Pinned = $false
$script:CardHandles = @{}
$script:RailHandle = [IntPtr]::Zero
$script:RailSegments = @{}
$script:RailDots = @{}
$script:CollapseAt = 0
$script:DeviceLabels = @{}
$script:BtKnown = @{}
$script:BtReady = $false
$script:RfKnown = @{}
$script:RfReady = $false
$script:CardList = @()

if (-not (Test-Path -LiteralPath $script:StateDir)) {
    New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null
}

$created = $false
$script:Mutex = [System.Threading.Mutex]::new($true, 'Global\DshSystemHudWidget', [ref]$created)
if (-not $created) { $script:Mutex.Dispose(); exit 0 }
try {
    Remove-Item -LiteralPath (Join-Path $script:StateDir 'widget.disabled') -Force -ErrorAction SilentlyContinue
} catch { }

function Write-HudLog([string]$message) {
    try {
        $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $message
        [System.IO.File]::AppendAllText($script:LogPath, $line + "`r`n", [System.Text.UTF8Encoding]::new($false))
    } catch { }
}

$script:BtWinRtReady = $false
$script:AsTaskGeneric = $null
try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $script:AsTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]
    [Windows.Devices.Enumeration.DeviceInformation, Windows.Devices.Enumeration, ContentType = WindowsRuntime] | Out-Null
    [Windows.Devices.Bluetooth.BluetoothDevice, Windows.Devices.Bluetooth, ContentType = WindowsRuntime] | Out-Null
    if ($script:AsTaskGeneric) { $script:BtWinRtReady = $true }
} catch { }

function Await-WinRt($operation, $resultType) {
    $asTask = $script:AsTaskGeneric.MakeGenericMethod($resultType)
    $netTask = $asTask.Invoke($null, @($operation))
    if (-not $netTask.Wait(2500)) { throw 'timeout' }
    return $netTask.Result
}

function Get-ConnectedBluetoothMacs {
    if (-not $script:BtWinRtReady) { return $null }
    $map = @{}
    try {
        $selector = [Windows.Devices.Bluetooth.BluetoothDevice]::GetDeviceSelectorFromPairingState($true)
        $infos = Await-WinRt ([Windows.Devices.Enumeration.DeviceInformation]::FindAllAsync($selector)) ([Windows.Devices.Enumeration.DeviceInformationCollection])
        foreach ($info in $infos) {
            try {
                $dev = Await-WinRt ([Windows.Devices.Bluetooth.BluetoothDevice]::FromIdAsync($info.Id)) ([Windows.Devices.Bluetooth.BluetoothDevice])
                if ($dev) {
                    if ("$($dev.ConnectionStatus)" -eq 'Connected') {
                        $mac = $dev.BluetoothAddress.ToString('X12')
                        if ($mac) { $map[$mac] = $true }
                    }
                    $dev.Dispose()
                }
            } catch { }
        }
        return $map
    } catch {
        return $null
    }
}

function Brush([string]$hex) {
    return (New-Object System.Windows.Media.BrushConverter).ConvertFromString($hex)
}

function BatteryColor([int]$pct) {
    if ($pct -lt 0) { return '#647184' }
    if ($pct -le 15) { return '#F87171' }
    if ($pct -le 40) { return '#FBBF24' }
    return '#4ADE80'
}

function Relative-Time([int64]$ms) {
    if ($ms -le 0) { return '' }
    $diff = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - $ms
    if ($diff -lt 60000) { return '刚刚' }
    if ($diff -lt 3600000) { return ('{0} 分钟前' -f [int]($diff / 60000)) }
    if ($diff -lt 86400000) { return ('{0} 小时前' -f [int]($diff / 3600000)) }
    return ('{0} 天前' -f [int]($diff / 86400000))
}

function Get-Brand([string]$name, [string]$vid) {
    if ($vid) {
        $table = @{
            '046D' = '罗技'; '24AE' = '雷柏'; '25A7' = '傲森'
            '0C45' = '松翰'; '045E' = '微软'; '1532' = '雷蛇'; '0B05' = '华硕'
            '04F2' = '群光'; '0BDA' = '瑞昱'; '05AC' = 'Apple'; '04D9' = 'Holtek'
            '3243' = '诺为'
        }
        if ($table.ContainsKey($vid)) { return $table[$vid] }
        return ('USB ' + $vid)
    }
    $map = [ordered]@{
        'redmi' = '小米'; 'xiaomi' = '小米'; '小米' = '小米'
        'airpods' = 'Apple'; 'beats' = 'Apple'; 'apple' = 'Apple'
        'sony' = 'Sony'; 'wh-' = 'Sony'; 'wf-' = 'Sony'
        'bose' = 'Bose'; 'jbl' = 'JBL'
        'galaxy' = '三星'; 'samsung' = '三星'
        'freebuds' = '华为'; 'huawei' = '华为'; '华为' = '华为'
        'edifier' = '漫步者'; '漫步者' = '漫步者'
        'relink' = 'Relink'; '脑机' = 'Relink'
        'logitech' = '罗技'; '罗技' = '罗技'
        'soundcore' = 'Anker'; 'anker' = 'Anker'
        'aula' = '狼蛛'; '狼蛛' = '狼蛛'
        'oppo' = 'OPPO'; 'vivo' = 'vivo'; 'honor' = '荣耀'
    }
    $lower = $name.ToLowerInvariant()
    foreach ($key in $map.Keys) {
        if ($lower.Contains($key)) { return $map[$key] }
    }
    return '蓝牙'
}

function Initialize-DeviceLabels {
    try {
        if (-not (Test-Path -LiteralPath $script:LabelPath)) {
            $default = @'
{}
'@
            [System.IO.File]::WriteAllText($script:LabelPath, $default, [System.Text.UTF8Encoding]::new($false))
        }
        $raw = Get-Content -LiteralPath $script:LabelPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($prop in $raw.PSObject.Properties) {
            $script:DeviceLabels[($prop.Name.ToUpperInvariant() -replace ":", "-")] = $prop.Value
        }
    } catch {
        Write-HudLog ('读取 devices.json 失败: ' + $_.Exception.Message)
    }
}

function New-Text([string]$text, [double]$size, [string]$color, [string]$weight = 'Normal') {
    $tb = [System.Windows.Controls.TextBlock]::new()
    $tb.Text = $text
    $tb.FontSize = $size
    $tb.Foreground = Brush $color
    $tb.FontWeight = switch ($weight) {
        'SemiBold' { [System.Windows.FontWeights]::SemiBold }
        'Bold' { [System.Windows.FontWeights]::Bold }
        'Light' { [System.Windows.FontWeights]::Light }
        default { [System.Windows.FontWeights]::Normal }
    }
    $tb.TextTrimming = [System.Windows.TextTrimming]::CharacterEllipsis
    return $tb
}

function New-Avatar([string]$label, [string]$brushColor, [double]$size = 24) {
    $border = [System.Windows.Controls.Border]::new()
    $border.Width = $size
    $border.Height = $size
    $border.CornerRadius = [System.Windows.CornerRadius]::new($size / 2)
    $border.Background = Brush ('#33' + $brushColor.TrimStart('#'))
    $border.VerticalAlignment = 'Center'
    $border.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
    $text = New-Text $label ($size * 0.4) $brushColor 'SemiBold'
    $text.HorizontalAlignment = 'Center'
    $text.VerticalAlignment = 'Center'
    $text.TextTrimming = 'None'
    $border.Child = $text
    return $border
}

function New-BatteryBar([int]$pct, [double]$width = 44) {
    $track = [System.Windows.Controls.Border]::new()
    $track.Width = $width
    $track.Height = 3
    $track.CornerRadius = [System.Windows.CornerRadius]::new(1.5)
    $track.Background = Brush '#26FFFFFF'
    $track.HorizontalAlignment = 'Right'
    $track.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
    if ($pct -ge 0) {
        $fill = [System.Windows.Controls.Border]::new()
        $fill.Height = 3
        $fill.CornerRadius = [System.Windows.CornerRadius]::new(1.5)
        $fill.Background = Brush (BatteryColor $pct)
        $fill.HorizontalAlignment = 'Left'
        $fill.Width = [Math]::Max(2, [Math]::Round($width * [Math]::Min(100, [Math]::Max(0, $pct)) / 100.0))
        $track.Child = $fill
    }
    return $track
}

function New-Pill([System.Windows.UIElement]$content, [double]$height, [string]$fill = '#B0101419', [double]$padH = 12) {
    $border = [System.Windows.Controls.Border]::new()
    $border.Height = $height
    $border.CornerRadius = [System.Windows.CornerRadius]::new($height / 2)
    $border.Background = Brush $fill
    $border.BorderBrush = Brush '#2EFFFFFF'
    $border.BorderThickness = [System.Windows.Thickness]::new(1)
    $border.Padding = [System.Windows.Thickness]::new($padH, 0, $padH, 0)
    $border.Child = $content
    $shadow = [System.Windows.Media.Effects.DropShadowEffect]::new()
    $shadow.BlurRadius = 8
    $shadow.ShadowDepth = 0
    $shadow.Opacity = 0.45
    $shadow.Color = [System.Windows.Media.Color]::FromArgb(255, 0, 0, 0)
    $border.Effect = $shadow
    return $border
}

function New-Chip([string]$text, [string]$color = '#8B97A8') {
    $tb = New-Text $text 9 $color 'SemiBold'
    $tb.VerticalAlignment = 'Center'
    return (New-Pill $tb 22 '#66101419' 10)
}

function Add-DragHandle($element, [System.Windows.Window]$window) {
    $element.Tag = $window
    $element.Cursor = [System.Windows.Input.Cursors]::SizeAll
    $element.Add_MouseLeftButtonDown({
        param($sender, $e)
        if ($e.ClickCount -ge 2) { Hide-Cards; return }
        if ($e.Button -eq [System.Windows.Input.MouseButton]::Left) {
            try {
                $w = $sender.Tag
                $w.DragMove()
                Save-Layout
            } catch { }
        }
    })
}

function New-HeaderPill([string]$title, [string]$accent, $card) {
    $grid = [System.Windows.Controls.Grid]::new()
    $grid.VerticalAlignment = 'Center'
    $c0 = [System.Windows.Controls.ColumnDefinition]::new(); $c0.Width = 'Auto'
    $c1 = [System.Windows.Controls.ColumnDefinition]::new(); $c1.Width = '*'
    $c2 = [System.Windows.Controls.ColumnDefinition]::new(); $c2.Width = 'Auto'
    $grid.ColumnDefinitions.Add($c0); $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add($c2)

    $dot = [System.Windows.Shapes.Ellipse]::new()
    $dot.Width = 7; $dot.Height = 7
    $dot.Fill = Brush $accent
    $dot.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
    $dot.VerticalAlignment = 'Center'
    $grid.Children.Add($dot) | Out-Null

    $titleBlock = New-Text $title 11.5 '#EAF1F8' 'SemiBold'
    $titleBlock.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($titleBlock, 1)
    $grid.Children.Add($titleBlock) | Out-Null

    $badge = New-Text '' 9 '#8B97A8'
    $badge.VerticalAlignment = 'Center'
    $badge.HorizontalAlignment = 'Right'
    $badge.TextTrimming = 'None'
    [System.Windows.Controls.Grid]::SetColumn($badge, 2)
    $grid.Children.Add($badge) | Out-Null
    $card.Badge = $badge

    $pill = New-Pill $grid 36 '#A010161D' 13
    $pill.Margin = [System.Windows.Thickness]::new(0, 0, 0, 5)
    Add-DragHandle $pill $card.Window
    return $pill
}

function New-DeviceRow([string]$avatar, [string]$avatarColor, [string]$title, [string]$subtitle, [int]$pct, [string]$rightText, [bool]$newlyConnected = $false) {
    $grid = [System.Windows.Controls.Grid]::new()
    $grid.VerticalAlignment = 'Center'
    $c0 = [System.Windows.Controls.ColumnDefinition]::new(); $c0.Width = 'Auto'
    $c1 = [System.Windows.Controls.ColumnDefinition]::new(); $c1.Width = '*'
    $c2 = [System.Windows.Controls.ColumnDefinition]::new(); $c2.Width = 'Auto'
    $grid.ColumnDefinitions.Add($c0); $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add($c2)

    $icon = New-Avatar $avatar $avatarColor 24
    [System.Windows.Controls.Grid]::SetColumn($icon, 0)
    $grid.Children.Add($icon) | Out-Null

    $text = [System.Windows.Controls.StackPanel]::new()
    $text.VerticalAlignment = 'Center'
    $titleBlock = New-Text $title 11 '#EAF1F8' 'SemiBold'
    $subBlock = New-Text $subtitle 8.5 '#7C899B'
    $text.Children.Add($titleBlock) | Out-Null
    $text.Children.Add($subBlock) | Out-Null
    [System.Windows.Controls.Grid]::SetColumn($text, 1)
    $grid.Children.Add($text) | Out-Null

    $right = [System.Windows.Controls.StackPanel]::new()
    $right.VerticalAlignment = 'Center'
    $right.HorizontalAlignment = 'Right'
    $pctBlock = New-Text $rightText 10 (BatteryColor $pct) 'SemiBold'
    $pctBlock.HorizontalAlignment = 'Right'
    $pctBlock.TextTrimming = 'None'
    $right.Children.Add($pctBlock) | Out-Null
    if ($pct -ge 0) { $right.Children.Add((New-BatteryBar $pct)) | Out-Null }
    [System.Windows.Controls.Grid]::SetColumn($right, 2)
    $grid.Children.Add($right) | Out-Null

    $pill = New-Pill $grid 42 '#B0101419' 10
    $pill.Margin = [System.Windows.Thickness]::new(0, 0, 0, 5)
    $pill.Add_MouseEnter({ param($sender, $e) $sender.Background = Brush '#C8101419' })
    $pill.Add_MouseLeave({ param($sender, $e) $sender.Background = Brush '#B0101419' })

    if ($newlyConnected) {
        $pill.Opacity = 0
        $fade = New-Object System.Windows.Media.Animation.DoubleAnimation
        $fade.From = 0.0
        $fade.To = 1.0
        $fade.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(360))
        $pill.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
        $shadow = $pill.Effect
        if ($shadow) {
            $shadow.Color = [System.Windows.Media.Color]::FromArgb(255, 74, 222, 128)
            $glow = New-Object System.Windows.Media.Animation.DoubleAnimation
            $glow.From = 0.95
            $glow.To = 0.35
            $glow.Duration = [System.Windows.Duration]::new([TimeSpan]::FromSeconds(2.2))
            $shadow.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::OpacityProperty, $glow)
        }
        $pctBlock.Text = '已连接'
        $pctBlock.Foreground = Brush '#4ADE80'
        $timer = New-Object System.Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromSeconds(2.6)
        $timer.Tag = [pscustomobject]@{ Block = $pctBlock; Text = $rightText; Pct = $pct }
        $timer.Add_Tick({
            param($sender, $e)
            $sender.Stop()
            $info = $sender.Tag
            $info.Block.Text = $info.Text
            $info.Block.Foreground = Brush (BatteryColor $info.Pct)
        })
        $timer.Start()
    }
    return $pill
}

function New-EmptyRow([string]$text) {
    $tb = New-Text $text 9.5 '#667386'
    $tb.Margin = [System.Windows.Thickness]::new(10, 4, 10, 6)
    return $tb
}

function New-SessionRow($session, [string]$statusOverride = '') {
    $grid = [System.Windows.Controls.Grid]::new()
    $grid.VerticalAlignment = 'Center'
    $c0 = [System.Windows.Controls.ColumnDefinition]::new(); $c0.Width = 'Auto'
    $c1 = [System.Windows.Controls.ColumnDefinition]::new(); $c1.Width = '*'
    $c2 = [System.Windows.Controls.ColumnDefinition]::new(); $c2.Width = 'Auto'
    $grid.ColumnDefinitions.Add($c0); $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add($c2)

    $dotHost = [System.Windows.Controls.Border]::new()
    $dotHost.Width = 14
    $dotHost.VerticalAlignment = 'Center'
    $dot = [System.Windows.Shapes.Ellipse]::new()
    $dot.Width = 6; $dot.Height = 6
    $dot.HorizontalAlignment = 'Left'
    if ($session.running) { $dot.Fill = Brush '#4ADE80' } else { $dot.Fill = Brush '#3D4757' }
    $dotHost.Child = $dot
    [System.Windows.Controls.Grid]::SetColumn($dotHost, 0)
    $grid.Children.Add($dotHost) | Out-Null

    $text = [System.Windows.Controls.StackPanel]::new()
    $text.VerticalAlignment = 'Center'
    $title = [string]$session.title
    if ([string]::IsNullOrWhiteSpace($title)) {
        $shortId = [string]$session.id
        if ($shortId.Length -gt 10) { $shortId = $shortId.Substring($shortId.Length - 8) }
        $title = '会话 ' + $shortId
    }
    $titleBlock = New-Text $title 10.5 '#EAF1F8' 'SemiBold'
    $subText = @()
    if ($session.cwd) { $subText += (Split-Path -Leaf ([string]$session.cwd)) }
    if ($session.origin -eq 'subagent') { $subText += '子会话' }
    $subBlock = New-Text ($subText -join ' · ') 8.5 '#667386'
    $text.Children.Add($titleBlock) | Out-Null
    if ($subBlock.Text) { $text.Children.Add($subBlock) | Out-Null }
    [System.Windows.Controls.Grid]::SetColumn($text, 1)
    $grid.Children.Add($text) | Out-Null

    if ($statusOverride) {
        $statusText = New-Text $statusOverride 8.5 '#8B97A8'
    } elseif ($session.running) {
        $statusText = New-Text '运行中' 9 '#4ADE80' 'SemiBold'
    } else {
        $statusText = New-Text (Relative-Time ([int64]$session.updatedAt)) 8.5 '#7C899B'
    }
    $statusText.HorizontalAlignment = 'Right'
    $statusText.VerticalAlignment = 'Center'
    $statusText.TextTrimming = 'None'
    [System.Windows.Controls.Grid]::SetColumn($statusText, 2)
    $grid.Children.Add($statusText) | Out-Null

    $fill = if ($session.running) { '#B016251D' } else { '#B0101419' }
    $pill = New-Pill $grid 42 $fill 10
    $pill.Margin = [System.Windows.Thickness]::new(0, 0, 0, 5)
    $pill.Cursor = [System.Windows.Input.Cursors]::Hand
    $pill.Tag = [string]$session.id
    $pill.Add_MouseEnter({ param($sender, $e) $sender.Background = Brush '#C8101419' })
    $pill.Add_MouseLeave({ param($sender, $e) $sender.Background = Brush '#B0101419' })
    $pill.Add_MouseLeftButtonUp({ param($sender, $e) Jump-Session ([string]$sender.Tag) })
    return $pill
}


function New-BatteryBody($card) {
    $grid = [System.Windows.Controls.Grid]::new()
    $grid.Margin = [System.Windows.Thickness]::new(6)
    $grid.VerticalAlignment = 'Center'
    $c0 = [System.Windows.Controls.ColumnDefinition]::new(); $c0.Width = 'Auto'
    $c1 = [System.Windows.Controls.ColumnDefinition]::new(); $c1.Width = 'Auto'
    $c2 = [System.Windows.Controls.ColumnDefinition]::new(); $c2.Width = '*'
    $grid.ColumnDefinitions.Add($c0); $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add($c2)

    $left = [System.Windows.Controls.StackPanel]::new()
    $left.Orientation = 'Horizontal'
    $left.VerticalAlignment = 'Center'
    $dot = [System.Windows.Shapes.Ellipse]::new()
    $dot.Width = 6; $dot.Height = 6
    $dot.Fill = Brush '#5AD1FF'
    $dot.Margin = [System.Windows.Thickness]::new(0, 0, 7, 0)
    $dot.VerticalAlignment = 'Center'
    $label = New-Text '本机电量' 10 '#8B97A8' 'SemiBold'
    $label.VerticalAlignment = 'Center'
    $left.Children.Add($dot) | Out-Null
    $left.Children.Add($label) | Out-Null
    $grid.Children.Add($left) | Out-Null

    $script:PcPercent = New-Text '--' 27 '#EAF1F8' 'Light'
    $script:PcPercent.MinWidth = 64
    $script:PcPercent.Margin = [System.Windows.Thickness]::new(8, 0, 6, 0)
    $script:PcPercent.VerticalAlignment = 'Center'
    $script:PcPercent.TextTrimming = 'None'
    [System.Windows.Controls.Grid]::SetColumn($script:PcPercent, 1)
    $grid.Children.Add($script:PcPercent) | Out-Null

    $right = [System.Windows.Controls.StackPanel]::new()
    $right.VerticalAlignment = 'Center'
    $script:PcState = New-Text '正在读取' 9.5 '#8B97A8' 'SemiBold'
    $track = [System.Windows.Controls.Border]::new()
    $track.Width = 90
    $track.Height = 5
    $track.CornerRadius = [System.Windows.CornerRadius]::new(2.5)
    $track.Background = Brush '#26FFFFFF'
    $track.HorizontalAlignment = 'Left'
    $track.Margin = [System.Windows.Thickness]::new(0, 5, 0, 0)
    $script:PcBar = [System.Windows.Controls.Border]::new()
    $script:PcBar.Height = 5
    $script:PcBar.CornerRadius = [System.Windows.CornerRadius]::new(2.5)
    $script:PcBar.Background = Brush '#4ADE80'
    $script:PcBar.HorizontalAlignment = 'Left'
    $script:PcBar.Width = 0
    $track.Child = $script:PcBar
    $script:PcDetail = New-Text '接通电源' 8.5 '#8B97A8'
    $right.Children.Add($script:PcState) | Out-Null
    $right.Children.Add($track) | Out-Null
    $right.Children.Add($script:PcDetail) | Out-Null
    [System.Windows.Controls.Grid]::SetColumn($right, 2)
    $grid.Children.Add($right) | Out-Null

    $pill = New-Pill $grid 76 '#B0101419' 12
    Add-DragHandle $pill $card.Window
    $card.Badge = $script:PcState
    return $pill
}

function New-DevicesBody($card) {
    $scroll = [System.Windows.Controls.ScrollViewer]::new()
    $scroll.VerticalScrollBarVisibility = 'Hidden'
    $scroll.HorizontalScrollBarVisibility = 'Disabled'
    $scroll.HorizontalContentAlignment = 'Stretch'
    $scroll.Margin = [System.Windows.Thickness]::new(6)
    $panel = [System.Windows.Controls.StackPanel]::new()
    $panel.Children.Add((New-HeaderPill '设备' '#A78BFA' $card)) | Out-Null
    $panel.Children.Add((New-Chip '蓝牙')) | Out-Null
    $script:BtList = [System.Windows.Controls.StackPanel]::new()
    $script:BtList.HorizontalAlignment = 'Stretch'
    $script:BtList.Margin = [System.Windows.Thickness]::new(0, 3, 0, 3)
    $panel.Children.Add($script:BtList) | Out-Null
    $panel.Children.Add((New-Chip '2.4G 无线')) | Out-Null
    $script:RfList = [System.Windows.Controls.StackPanel]::new()
    $script:RfList.HorizontalAlignment = 'Stretch'
    $script:RfList.Margin = [System.Windows.Thickness]::new(0, 3, 0, 0)
    $panel.Children.Add($script:RfList) | Out-Null
    $scroll.Content = $panel
    return $scroll
}

function New-DshBody($card) {
    $panel = [System.Windows.Controls.StackPanel]::new()
    $panel.Margin = [System.Windows.Thickness]::new(6)
    $panel.Children.Add((New-HeaderPill 'DSH 会话' '#4ADE80' $card)) | Out-Null

    $statusGrid = [System.Windows.Controls.Grid]::new()
    $statusGrid.VerticalAlignment = 'Center'
    $sc0 = [System.Windows.Controls.ColumnDefinition]::new(); $sc0.Width = 'Auto'
    $sc1 = [System.Windows.Controls.ColumnDefinition]::new(); $sc1.Width = 'Auto'
    $sc2 = [System.Windows.Controls.ColumnDefinition]::new(); $sc2.Width = '*'
    $statusGrid.ColumnDefinitions.Add($sc0); $statusGrid.ColumnDefinitions.Add($sc1); $statusGrid.ColumnDefinitions.Add($sc2)
    $script:DshDot = [System.Windows.Shapes.Ellipse]::new()
    $script:DshDot.Width = 6; $script:DshDot.Height = 6
    $script:DshDot.Fill = Brush '#5A6472'
    $script:DshDot.VerticalAlignment = 'Center'
    $script:DshDot.Margin = [System.Windows.Thickness]::new(0, 0, 6, 0)
    $statusGrid.Children.Add($script:DshDot) | Out-Null
    $script:DshStateText = New-Text 'DSH 离线' 9.5 '#8B97A8' 'SemiBold'
    $script:DshStateText.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($script:DshStateText, 1)
    $statusGrid.Children.Add($script:DshStateText) | Out-Null
    $script:DshMeta = New-Text '' 8.5 '#8B97A8'
    $script:DshMeta.VerticalAlignment = 'Center'
    $script:DshMeta.HorizontalAlignment = 'Right'
    $script:DshMeta.TextTrimming = 'None'
    [System.Windows.Controls.Grid]::SetColumn($script:DshMeta, 2)
    $statusGrid.Children.Add($script:DshMeta) | Out-Null
    $statusPill = New-Pill $statusGrid 28 '#66101419' 12
    $statusPill.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
    $panel.Children.Add($statusPill) | Out-Null

    $scroll = [System.Windows.Controls.ScrollViewer]::new()
    $scroll.VerticalScrollBarVisibility = 'Hidden'
    $scroll.HorizontalScrollBarVisibility = 'Disabled'
    $scroll.MaxHeight = 190
    $scroll.HorizontalContentAlignment = 'Stretch'
    $script:SessionList = [System.Windows.Controls.StackPanel]::new()
    $script:SessionList.HorizontalAlignment = 'Stretch'
    $scroll.Content = $script:SessionList
    $panel.Children.Add($scroll) | Out-Null

    $footer = [System.Windows.Controls.Grid]::new()
    $footer.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
    $script:ChannelText = New-Text '正在连接…' 8.5 '#8B97A8'
    $script:ChannelText.VerticalAlignment = 'Center'
    $channelPill = New-Pill $script:ChannelText 22 '#66101419' 10
    $channelPill.HorizontalAlignment = 'Left'
    $footer.Children.Add($channelPill) | Out-Null
    $script:BtnLaunch = [System.Windows.Controls.Button]::new()
    $script:BtnLaunch.Content = '启动 DSH'
    $script:BtnLaunch.Height = 22
    $script:BtnLaunch.Padding = [System.Windows.Thickness]::new(10, 0, 10, 0)
    $script:BtnLaunch.FontSize = 9
    $script:BtnLaunch.Background = Brush '#332E8BFF'
    $script:BtnLaunch.Foreground = Brush '#9BDCFF'
    $script:BtnLaunch.BorderThickness = [System.Windows.Thickness]::new(0)
    $script:BtnLaunch.Cursor = [System.Windows.Input.Cursors]::Hand
    $script:BtnLaunch.HorizontalAlignment = 'Right'
    $script:BtnLaunch.Visibility = 'Collapsed'
    $script:BtnLaunch.Add_Click({ try { Start-Process 'dsh://open' -ErrorAction SilentlyContinue } catch { } })
    $footer.Children.Add($script:BtnLaunch) | Out-Null
    $panel.Children.Add($footer) | Out-Null
    return $panel
}

function Update-PcCard {
    $pct = -1
    try {
        $battery = Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($battery -and $null -ne $battery.EstimatedChargeRemaining) { $pct = [int]$battery.EstimatedChargeRemaining }
    } catch { }
    $ps = [System.Windows.Forms.SystemInformation]::PowerStatus
    if ($pct -lt 0 -and $ps.BatteryLifePercent -ge 0 -and $ps.BatteryLifePercent -le 100) {
        $pct = [int]$ps.BatteryLifePercent
    }
    $onAc = $ps.PowerLineStatus -eq [System.Windows.Forms.PowerLineStatus]::Online
    $charging = ($ps.BatteryChargeStatus -band [System.Windows.Forms.BatteryChargeStatus]::Charging) -ne 0
    if ($pct -lt 0) {
        $script:PcPercent.Text = '--'
        $script:PcBar.Width = 0
        $script:PcState.Text = '没有电池'
        $script:PcDetail.Text = '没有可读的电池'
        $script:BatteryCard.Badge.Text = '无电池'
        return
    }
    $script:PcPercent.Text = ('{0}%' -f $pct)
    $script:PcBar.Width = [Math]::Max(2, [Math]::Round(150 * $pct / 100.0))
    $script:PcBar.Background = Brush (BatteryColor $pct)
    $state = if ($onAc) { '已接电源' } else { '电池供电' }
    if ($charging) { $state = '正在充电' }
    $script:PcState.Text = $state
    $script:PcDetail.Text = if ($onAc) { '接通电源' } else { '使用电池供电' }
}

function Update-DevicesCard {
    $batMap = @{}
    $batNames = @{}
    $connectedMap = Get-ConnectedBluetoothMacs
    try {
        foreach ($b in @([HudPnp]::BluetoothBatteries())) {
            $bmac = ''
            if ($b.InstanceId -match 'DEV_([0-9A-Fa-f]{12})') { $bmac = $Matches[1].ToUpperInvariant() }
            elseif ($b.InstanceId -match '&([0-9A-Fa-f]{12})(?:_|$)') { $bmac = $Matches[1].ToUpperInvariant() }
            if (-not $bmac) { continue }
            if ($b.Battery -ge 0 -and $b.Battery -le 100) {
                $batMap[$bmac] = [int]$b.Battery
                if ($b.Name) { $batNames[$bmac] = [string]$b.Name }
            }
        }
    } catch {
        Write-HudLog ('蓝牙电量读取失败: ' + $_.Exception.Message)
    }

    $bt = @()
    try {
        $devices = @([HudPnp]::Bluetooth())
        $seen = @{}
        foreach ($d in $devices) {
            if (-not ($d.InstanceId -like 'BTHENUM\DEV_*' -or $d.InstanceId -like 'BTHLE\DEV_*')) { continue }
            $mac = ''
            if ($d.InstanceId -match 'DEV_([0-9A-Fa-f]{12})') { $mac = $Matches[1].ToUpperInvariant() }
            if ($null -ne $connectedMap -and -not ($mac -and $connectedMap.ContainsKey($mac))) { continue }
            $key = if ($mac) { $mac } else { $d.InstanceId }
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            $name = [string]$d.Name
            if (-not $name) { $name = [string]$d.BusDesc }
            if (-not $name -and $mac -and $batNames.ContainsKey($mac)) { $name = $batNames[$mac] }
            $name = $name -replace '\s*(Hands-Free AG|Hands-Free|Avrcp 传输|Avrcp Transport|设备标识服务|Device Identification).*$', ''
            $name = $name.Trim()
            if (-not $name) { continue }
            $battery = if ($mac -and $batMap.ContainsKey($mac)) { $batMap[$mac] } else { [int]$d.Battery }
            if ($battery -lt 0 -or $battery -gt 100) { $battery = -1 }
            $isNew = ($script:BtReady -and $mac -and -not $script:BtKnown.ContainsKey($mac))
            $bt += [pscustomobject]@{
                Mac = $mac
                Name = $name
                Brand = (Get-Brand $name '')
                Battery = $battery
                New = [bool]$isNew
            }
        }
        foreach ($bmac in @($batMap.Keys)) {
            if ($null -ne $connectedMap -and -not $connectedMap.ContainsKey($bmac)) { continue }
            if ($seen.ContainsKey($bmac)) { continue }
            $name = [string]$batNames[$bmac]
            $name = $name -replace '\s*(Hands-Free AG|Hands-Free|Avrcp 传输|Avrcp Transport).*$', ''
            $name = $name.Trim()
            if (-not $name) { continue }
            $isNew = ($script:BtReady -and -not $script:BtKnown.ContainsKey($bmac))
            $bt += [pscustomobject]@{
                Mac = $bmac
                Name = $name
                Brand = (Get-Brand $name '')
                Battery = $batMap[$bmac]
                New = [bool]$isNew
            }
        }
    } catch {
        Write-HudLog ('蓝牙枚举失败: ' + $_.Exception.Message)
    }
    $nowKnown = @{}
    foreach ($item in $bt) { if ($item.Mac) { $nowKnown[$item.Mac] = $true } }
    $script:BtKnown = $nowKnown
    $script:BtReady = $true

    $rf = @()
    try {
        $btKeys = @{}
        foreach ($radio in @([HudPnp]::Bluetooth())) {
            if ($radio.InstanceId -like 'USB\VID_*' -and $radio.InstanceId -match 'VID_([0-9A-Fa-f]{4})&PID_([0-9A-Fa-f]{4})') {
                $btKeys[($Matches[1] + '-' + $Matches[2]).ToUpperInvariant()] = $true
            }
        }
        foreach ($d in @([HudPnp]::Usb())) {
            if ($d.InstanceId -notlike 'USB\VID_*') { continue }
            $vendorId = ''; $productId = ''
            if ($d.InstanceId -match 'VID_([0-9A-Fa-f]{4})&PID_([0-9A-Fa-f]{4})') {
                $vendorId = $Matches[1].ToUpperInvariant(); $productId = $Matches[2].ToUpperInvariant()
            }
            if ($vendorId -and $btKeys.ContainsKey("$vendorId-$productId")) { continue }
            $desc = [string]$d.BusDesc
            if (-not $desc) { $desc = [string]$d.Name }
            if (-not $desc) { continue }
            if ($desc -notmatch '2\.4G|Wireless|Receiver|Dongle|无线') { continue }
            $key = ('{0}-{1}' -f $vendorId, $productId).ToUpperInvariant()
            $label = $script:DeviceLabels[$key]
            $brand = if ($label -and $label.brand) { [string]$label.brand } else { Get-Brand $desc $vendorId }
            $model = ''
            if ($label -and $label.model) {
                $model = [string]$label.model
            } else {
                if ($d.InstanceId -match '\\([^\\]+)$') { $model = $Matches[1] }
                if ($model -match '^[0-9A-Fa-f&]+$') { $model = '' }
            }
            $title = if ($model) { $model } else { $desc }
            $sub = if ($model) { '{0} · 2.4G 无线' -f $brand } else { '{0} · 2.4G 无线 · {1}' -f $brand, $desc }
            $isNew = ($script:RfReady -and -not $script:RfKnown.ContainsKey($d.InstanceId))
            $rf += [pscustomobject]@{
                Name = $title
                Sub = $sub
                Key = $d.InstanceId
                New = [bool]$isNew
            }
        }
    } catch {
        Write-HudLog ('2.4G 枚举失败: ' + $_.Exception.Message)
    }
    $nowKnown = @{}
    foreach ($item in $rf) { $nowKnown[$item.Key] = $true }
    $script:RfKnown = $nowKnown
    $script:RfReady = $true

    $script:BtList.Children.Clear()
    if ($bt.Count -eq 0) {
        $script:BtList.Children.Add((New-EmptyRow '没有已连接的蓝牙设备')) | Out-Null
    } else {
        foreach ($item in $bt) {
            $initial = if ($item.Brand.Length -gt 0) { $item.Brand.Substring(0, 1) } else { 'B' }
            $right = if ($item.Battery -ge 0) { '{0}%' -f $item.Battery } else { '未上报' }
            $script:BtList.Children.Add((New-DeviceRow $initial '#5AD1FF' $item.Name ('{0} · 已连接' -f $item.Brand) $item.Battery $right $item.New)) | Out-Null
        }
    }
    $script:RfList.Children.Clear()
    if ($rf.Count -eq 0) {
        $script:RfList.Children.Add((New-EmptyRow '没有检测到 2.4G 接收器')) | Out-Null
    } else {
        foreach ($item in $rf) {
            $script:RfList.Children.Add((New-DeviceRow '2.4' '#A78BFA' $item.Name $item.Sub -1 '未上报' $item.New)) | Out-Null
        }
    }
    $script:DevicesCard.Badge.Text = ('{0} + {1}' -f $bt.Count, $rf.Count)
}

function Update-DshCard {
    $state = $null
    $online = $false
    try {
        if (Test-Path -LiteralPath $script:StatePath) {
            $raw = Get-Content -LiteralPath $script:StatePath -Raw -Encoding UTF8
            if ($raw) {
                $state = $raw | ConvertFrom-Json
                $age = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - [int64]$state.updatedAt
                $online = $age -lt 15000
            }
        }
    } catch {
        Write-HudLog ('读取 state.json 失败: ' + $_.Exception.Message)
    }
    $script:SessionList.Children.Clear()
    if (-not $online) {
        $script:DshDot.Fill = Brush '#F87171'
        $script:DshStateText.Text = 'DSH 离线'
        $script:DshMeta.Text = ''
        $script:ChannelText.Text = 'DSH 未连接'
        $script:BtnLaunch.Visibility = 'Visible'
        $script:DshCard.Badge.Text = '离线'
        $script:SessionList.Children.Add((New-EmptyRow 'DSH 没有在运行，或插件还没加载。')) | Out-Null
        return
    }
    $script:DshDot.Fill = Brush '#4ADE80'
    $script:DshStateText.Text = 'DSH 在线'
    $script:BtnLaunch.Visibility = 'Collapsed'

    $all = @($state.sessions | Where-Object { $null -ne $_ })
    $visible = @($all | Where-Object { $_.origin -ne 'subagent' -and -not $_.blank })
    $running = @($visible | Where-Object { $_.running } | Sort-Object -Property @{ Expression = 'updatedAt'; Descending = $true })
    $done = @($visible | Where-Object { -not $_.running } | Sort-Object -Property @{ Expression = 'updatedAt'; Descending = $true })

    $script:DshMeta.Text = ('{0} 个会话 · {1} 运行中' -f $visible.Count, $running.Count)
    $script:DshCard.Badge.Text = ('{0} 运行中' -f $running.Count)

    $added = 0
    foreach ($session in $running) {
        $script:SessionList.Children.Add((New-SessionRow $session)) | Out-Null
        $added++
    }
    if ($done.Count -gt 0) {
        $last = $done[0]
        $status = '已完成'
        if ($last.updatedAt) { $status = '已完成 · ' + (Relative-Time ([int64]$last.updatedAt)) }
        $script:SessionList.Children.Add((New-SessionRow $last $status)) | Out-Null
        $added++
    }
    if ($added -eq 0) {
        $script:SessionList.Children.Add((New-EmptyRow '没有正在运行的会话。')) | Out-Null
    }

    $clientOk = ($state.clientPolls -gt 0) -and (([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - [int64]$state.lastClientPollAt) -lt 25000)
    $script:ChannelText.Text = if ($clientOk) { '跳转通道已连接' } else { '跳转通道未连接 · 刷新 DSH 页面' }
}


function Jump-Session([string]$sessionId) {
    if ([string]::IsNullOrWhiteSpace($sessionId)) { return }
    try {
        $payload = [ordered]@{
            action = 'open'
            sessionId = $sessionId
            ts = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        } | ConvertTo-Json -Compress
        $temp = $script:OpenPath + '.tmp'
        [System.IO.File]::WriteAllText($temp, $payload, [System.Text.UTF8Encoding]::new($false))
        if (Test-Path -LiteralPath $script:OpenPath) { Remove-Item -LiteralPath $script:OpenPath -Force }
        Move-Item -LiteralPath $temp -Destination $script:OpenPath -Force
        Write-HudLog ('跳转请求: ' + $sessionId)
    } catch {
        Write-HudLog ('写 open.json 失败: ' + $_.Exception.Message)
    }
    try { Start-Process 'dsh://open' -ErrorAction SilentlyContinue } catch { }
}

function Enable-Acrylic([System.Windows.Window]$window) {
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($window)
        $hwnd = $helper.Handle
        if ($hwnd -eq [IntPtr]::Zero) { return }
        $source = [System.Windows.Interop.HwndSource]::FromHwnd($hwnd)
        if ($source -and $source.CompositionTarget) {
            $source.CompositionTarget.BackgroundColor = [System.Windows.Media.Colors]::Transparent
        }
        $accent = New-Object HudNative+AccentPolicy
        $accent.AccentState = 4
        $accent.AccentFlags = 2
        $accent.GradientColor = 1713379346
        $size = [System.Runtime.InteropServices.Marshal]::SizeOf($accent)
        $ptr = [System.Runtime.InteropServices.Marshal]::AllocHGlobal($size)
        [System.Runtime.InteropServices.Marshal]::StructureToPtr($accent, $ptr, $false)
        $data = New-Object HudNative+WindowCompositionAttributeData
        $data.Attribute = 19
        $data.Data = $ptr
        $data.SizeOfData = $size
        [void][HudNative]::SetWindowCompositionAttribute($hwnd, [ref]$data)
        [System.Runtime.InteropServices.Marshal]::FreeHGlobal($ptr)
        $dark = 1
        [void][HudNative]::DwmSetWindowAttribute($hwnd, 20, [ref]$dark, 4)
        $round = 2
        [void][HudNative]::DwmSetWindowAttribute($hwnd, 33, [ref]$round, 4)
    } catch {
        Write-HudLog ('亚克力效果失败: ' + $_.Exception.Message)
    }
}

function New-CardWindow([string]$id, [string]$title, [string]$accent, [double]$width, [double]$height) {
    $xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="$width" Height="$height" WindowStyle="None" ResizeMode="NoResize"
        ShowInTaskbar="False" ShowActivated="False" Topmost="True"
        AllowsTransparency="True" Background="Transparent"
        FontFamily="Microsoft YaHei UI" TextOptions.TextFormattingMode="Ideal" UseLayoutRounding="True">
  <Grid>
    <ContentControl x:Name="Body"/>
  </Grid>
</Window>
"@
    $reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
    $window = [Windows.Markup.XamlReader]::Load($reader)
    $window.Title = '系统监控 · ' + $title
    $window.Add_Closing({
        param($sender, $e)
        if (-not $script:Exiting) {
            $e.Cancel = $true
            Hide-Cards
        }
    })
    return [pscustomobject]@{
        Id = $id
        Window = $window
        Body = $window.FindName('Body')
        Badge = $null
    }
}


function Load-Layout {
    $script:Layout = @{}
    try {
        if (Test-Path -LiteralPath $script:LayoutPath) {
            $raw = Get-Content -LiteralPath $script:LayoutPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($prop in $raw.PSObject.Properties) {
                $script:Layout[$prop.Name] = $prop.Value
            }
        }
    } catch { }
}

function Save-Layout {
    try {
        $obj = [ordered]@{}
        foreach ($card in $script:CardList) {
            $obj[$card.Id] = [ordered]@{ left = [Math]::Round($card.Window.Left, 1); top = [Math]::Round($card.Window.Top, 1) }
        }
        [System.IO.File]::WriteAllText($script:LayoutPath, ($obj | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
    } catch { }
}

function Get-CursorOverInfo {
    $p = New-Object HudNative+POINT
    if (-not [HudNative]::GetCursorPos([ref]$p)) { return $null }
    $h = [HudNative]::WindowFromPoint($p)
    if ($h -eq [IntPtr]::Zero) { return $null }
    $root = [HudNative]::GetAncestor($h, 2)
    if ($root -eq [IntPtr]::Zero) { $root = $h }
    $proc = [uint32]0
    [void][HudNative]::GetWindowThreadProcessId($root, [ref]$proc)
    if ($proc -ne [uint32]$script:MyPid) { return $null }
    if ($script:RailHandle -ne [IntPtr]::Zero -and $root -eq $script:RailHandle) {
        return [pscustomobject]@{ Kind = 'rail'; Id = '' }
    }
    foreach ($key in @($script:CardHandles.Keys)) {
        if ($script:CardHandles[$key] -eq $root) {
            return [pscustomobject]@{ Kind = 'card'; Id = [string]$key }
        }
    }
    return [pscustomobject]@{ Kind = 'own'; Id = '' }
}

function Update-RailHighlight([string]$id) {
    foreach ($key in @('battery', 'devices', 'dsh')) {
        $seg = $script:RailSegments[$key]
        $dot = $script:RailDots[$key]
        if (-not $seg -or -not $dot) { continue }
        if ($key -eq $id) {
            $seg.Background = Brush '#2EFFFFFF'
            $dot.Width = 9
            $dot.Height = 9
            $dot.Opacity = 1.0
        } else {
            $seg.Background = Brush 'Transparent'
            $dot.Width = 7
            $dot.Height = 7
            $dot.Opacity = 0.6
        }
    }
}

function Show-Card([string]$id, [bool]$pin = $false) {
    if (-not $id) { return }
    $script:Pinned = $pin
    foreach ($card in $script:CardList) {
        if ($card.Id -eq $id) {
            if (-not $card.Window.IsVisible) { $card.Window.Show() }
            try {
                $helper = New-Object System.Windows.Interop.WindowInteropHelper($card.Window)
                $script:CardHandles[$card.Id] = $helper.Handle
            } catch { }
        } else {
            $card.Window.Hide()
        }
    }
    $script:ActiveCard = $id
    $script:LastCard = $id
    $script:CollapseAt = 0
    Update-RailHighlight $id
}

function Hide-Cards {
    foreach ($card in $script:CardList) {
        $card.Window.Hide()
    }
    $script:ActiveCard = $null
    $script:Pinned = $false
    $script:CollapseAt = 0
    Update-RailHighlight ''
}

function Toggle-Cards {
    if ($script:ActiveCard) {
        Hide-Cards
    } else {
        $id = if ($script:LastCard) { $script:LastCard } else { 'battery' }
        Show-Card $id $true
    }
}

function Set-InitialPosition($card, [double]$defLeft, [double]$defTop, [double]$scale, [double]$workW, [double]$workH) {
    $saved = $script:Layout[$card.Id]
    $left = $defLeft
    $top = $defTop
    if ($saved) { $left = [double]$saved.left; $top = [double]$saved.top }
    $maxLeft = [Math]::Max(0, $workW - $card.Window.Width)
    $maxTop = [Math]::Max(0, $workH - $card.Window.Height)
    $card.Window.Left = [Math]::Min([Math]::Max(0, $left), $maxLeft)
    $card.Window.Top = [Math]::Min([Math]::Max(0, $top), $maxTop)
}

function Set-Autostart([bool]$enabled) {
    try {
        $startup = [Environment]::GetFolderPath('Startup')
        $lnk = Join-Path $startup 'DSH System HUD.lnk'
        if ($enabled) {
            $shell = New-Object -ComObject WScript.Shell
            $shortcut = $shell.CreateShortcut($lnk)
            $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
            $shortcut.Arguments = '"' + (Join-Path $script:Root 'start.vbs') + '"'
            $shortcut.WorkingDirectory = $script:Root
            $shortcut.Description = 'DSH 系统监控 HUD'
            $shortcut.Save()
        } else {
            if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force }
        }
    } catch {
        Write-HudLog ('开机自启设置失败: ' + $_.Exception.Message)
    }
}

# ------------------------------------------------------------
#  初始化
# ------------------------------------------------------------
$script:App = New-Object System.Windows.Application
$script:App.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown

Initialize-DeviceLabels
Load-Layout

$scale = 1
try {
    $dpiSource = [System.Windows.Media.VisualTreeHelper]::GetDpi((New-Object System.Windows.Window))
    if ($dpiSource.DpiScaleX -gt 0) { $scale = $dpiSource.DpiScaleX }
} catch {
    try { $scale = [Math]::Round([System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width / 1706.0, 2) } catch { $scale = 1 }
}
$work = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$workW = $work.Width / $scale
$workH = $work.Height / $scale

$batteryCard = New-CardWindow 'battery' '本机电量' '#5AD1FF' 292 96
$devicesCard = New-CardWindow 'devices' '设备' '#A78BFA' 322 316
$dshCard = New-CardWindow 'dsh' 'DSH 会话' '#4ADE80' 362 300
$script:BatteryCard = $batteryCard
$script:DevicesCard = $devicesCard
$script:DshCard = $dshCard
$script:CardList = @($batteryCard, $devicesCard, $dshCard)

$railLeft = $workW - 18
$railTop = ($workH - 176) / 2
Set-InitialPosition $batteryCard ($railLeft - 302) ($railTop - 15) $scale $workW $workH
Set-InitialPosition $devicesCard ($railLeft - 332) ($railTop - 71) $scale $workW $workH
Set-InitialPosition $dshCard ($railLeft - 372) ($railTop - 9) $scale $workW $workH

$batteryCard.Body.Content = New-BatteryBody $batteryCard
$devicesCard.Body.Content = New-DevicesBody $devicesCard
$dshCard.Body.Content = New-DshBody $dshCard

# 右侧常驻细条
# 右侧常驻细条：三段，各对应一张卡
$railXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:shell="clr-namespace:System.Windows.Shell;assembly=PresentationFramework"
        Width="18" Height="176" WindowStyle="None" ResizeMode="NoResize"
        ShowInTaskbar="False" Topmost="True" AllowsTransparency="False" Background="#01000000">
  <shell:WindowChrome.WindowChrome>
    <shell:WindowChrome CaptionHeight="0" ResizeBorderThickness="0" GlassFrameThickness="0" CornerRadius="0" UseAeroCaptionButtons="False"/>
  </shell:WindowChrome.WindowChrome>
  <Border CornerRadius="9" BorderBrush="#66FFFFFF" BorderThickness="1">
    <Border.Background>
      <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
        <GradientStop Color="#CC22C7F2" Offset="0"/>
        <GradientStop Color="#CC7C6CF0" Offset="0.55"/>
        <GradientStop Color="#CC3EDC9A" Offset="1"/>
      </LinearGradientBrush>
    </Border.Background>
    <StackPanel VerticalAlignment="Center" Margin="0,6,0,6">
      <Border x:Name="SegBattery" Height="50" Margin="2" Background="Transparent" CornerRadius="7">
        <Ellipse x:Name="DotBattery" Width="8" Height="8" Fill="#5AD1FF" HorizontalAlignment="Center" VerticalAlignment="Center"/>
      </Border>
      <Border x:Name="SegDevices" Height="50" Margin="2" Background="Transparent" CornerRadius="7">
        <Ellipse x:Name="DotDevices" Width="8" Height="8" Fill="#A78BFA" HorizontalAlignment="Center" VerticalAlignment="Center"/>
      </Border>
      <Border x:Name="SegDsh" Height="50" Margin="2" Background="Transparent" CornerRadius="7">
        <Ellipse x:Name="DotDsh" Width="8" Height="8" Fill="#4ADE80" HorizontalAlignment="Center" VerticalAlignment="Center"/>
      </Border>
    </StackPanel>
  </Border>
</Window>
"@
$railReader = New-Object System.Xml.XmlNodeReader ([xml]$railXaml)
$script:RailWindow = [Windows.Markup.XamlReader]::Load($railReader)
$script:RailWindow.Title = '系统监控'
$script:RailWindow.Left = $workW - 18
$script:RailWindow.Top = ($workH - 176) / 2
$script:RailWindow.ShowActivated = $false
$script:RailWindow.Add_SourceInitialized({
    param($sender, $e)
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($sender)
        $round = 2
        [void][HudNative]::DwmSetWindowAttribute($helper.Handle, 33, [ref]$round, 4)
    } catch { }
})

$script:RailSegments = @{
    battery = $script:RailWindow.FindName('SegBattery')
    devices = $script:RailWindow.FindName('SegDevices')
    dsh = $script:RailWindow.FindName('SegDsh')
}
$script:RailDots = @{
    battery = $script:RailWindow.FindName('DotBattery')
    devices = $script:RailWindow.FindName('DotDevices')
    dsh = $script:RailWindow.FindName('DotDsh')
}
$script:RailSegments['battery'].Add_MouseEnter({ Show-Card 'battery' })
$script:RailSegments['devices'].Add_MouseEnter({ Show-Card 'devices' })
$script:RailSegments['dsh'].Add_MouseEnter({ Show-Card 'dsh' })

$railHelper = New-Object System.Windows.Interop.WindowInteropHelper($script:RailWindow)
[void]$railHelper.EnsureHandle()
$script:RailHandle = $railHelper.Handle
Update-RailHighlight ''



# 托盘
$bmp = New-Object System.Drawing.Bitmap 32, 32
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.Clear([System.Drawing.Color]::Transparent)
$g.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 18, 21, 26))), 1, 1, 30, 30)
$pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(255, 90, 209, 255)), 2
$g.DrawRectangle($pen, 7, 10, 18, 11)
$g.FillRectangle((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 74, 222, 128))), 10, 13, 9, 5)
$g.DrawLine($pen, 16, 22, 16, 25)
$g.DrawLine($pen, 11, 25, 21, 25)
$g.Dispose()
$script:Hicon = $bmp.GetHicon()
$script:TrayIcon = [System.Drawing.Icon]::FromHandle($script:Hicon)
$script:Notify = New-Object System.Windows.Forms.NotifyIcon
$script:Notify.Icon = $script:TrayIcon
$script:Notify.Text = '系统监控 · DSH'
$script:Notify.Visible = $true
$script:Menu = New-Object System.Windows.Forms.ContextMenuStrip
$miToggle = $script:Menu.Items.Add('显示 / 收起')
$miToggle.Add_Click({ Toggle-Cards })
$miRefresh = $script:Menu.Items.Add('立即刷新')
$miRefresh.Add_Click({ Update-PcCard; Update-DevicesCard; Update-DshCard })
$script:Menu.Items.Add('-') | Out-Null
$miAuto = $script:Menu.Items.Add('开机自启')
$miAuto.CheckOnClick = $true
$miAuto.Checked = Test-Path -LiteralPath (Join-Path ([Environment]::GetFolderPath('Startup')) 'DSH System HUD.lnk')
$miAuto.Add_Click({ Set-Autostart $miAuto.Checked })
$script:Menu.Items.Add('-') | Out-Null
$miExit = $script:Menu.Items.Add('退出')
$miExit.Add_Click({
    $script:Exiting = $true
    try {
        [System.IO.File]::WriteAllText((Join-Path $script:StateDir 'widget.disabled'), (Get-Date -Format o), [System.Text.UTF8Encoding]::new($false))
    } catch { }
    if ($script:Notify) { $script:Notify.Visible = $false; $script:Notify.Dispose() }
    try { $script:App.Shutdown() } catch { }
})
$script:Notify.ContextMenuStrip = $script:Menu
$script:Notify.Add_MouseClick({
    param($sender, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Toggle-Cards }
})

# 定时器
$script:HwTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:HwTimer.Interval = [TimeSpan]::FromSeconds(30)
$script:HwTimer.Add_Tick({
    try { Update-PcCard; Update-DevicesCard } catch { Write-HudLog ('硬件刷新失败: ' + $_.Exception.Message) }
})
$script:HwTimer.Start()

$script:DshTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:DshTimer.Interval = [TimeSpan]::FromSeconds(2)
$script:DshTimer.Add_Tick({
    try { Update-DshCard } catch { Write-HudLog ('DSH 刷新失败: ' + $_.Exception.Message) }
})
$script:DshTimer.Start()

$script:HoverTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:HoverTimer.Interval = [TimeSpan]::FromMilliseconds(180)
$script:HoverTimer.Add_Tick({
    try {
        $info = Get-CursorOverInfo
        if ($info) {
            $script:CollapseAt = 0
            if ($info.Kind -eq 'card' -and $script:ActiveCard -ne $info.Id) {
                Show-Card $info.Id
            }
        } elseif ($script:ActiveCard -and -not $script:Pinned) {
            if ($script:CollapseAt -eq 0) {
                $script:CollapseAt = [Environment]::TickCount + 700
            } elseif ([Environment]::TickCount -ge $script:CollapseAt) {
                Hide-Cards
                $script:CollapseAt = 0
            }
        }
    } catch { }
})
$script:HoverTimer.Start()

$script:AliveTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:AliveTimer.Interval = [TimeSpan]::FromSeconds(5)
$script:AliveTimer.Add_Tick({
    try { [System.IO.File]::WriteAllText($script:AlivePath, (Get-Date -Format o), [System.Text.UTF8Encoding]::new($false)) } catch { }
})
$script:AliveTimer.Start()

Update-PcCard
Update-DevicesCard
Update-DshCard
try { [System.IO.File]::WriteAllText($script:AlivePath, (Get-Date -Format o), [System.Text.UTF8Encoding]::new($false)) } catch { }
Write-HudLog '组件启动（多窗口）'

$script:App.Run($script:RailWindow) | Out-Null

$script:Exiting = $true
if ($script:Notify) { $script:Notify.Visible = $false; $script:Notify.Dispose() }
try { $script:Mutex.ReleaseMutex() } catch { }
$script:Mutex.Dispose()
