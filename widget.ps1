# Widget quote: i limiti d'uso di Claude, Codex e Antigravity in una striscia sulla barra delle applicazioni (il clic apre
# il pannello ad anelli) oppure in una finestra libera.
# I dati arrivano da quote.mjs (una riga JSON); qui c'è solo la grafica. Avvio senza console: avvia.vbs
# -Data <file.json> usa dati finti; -Screenshot <file.png> salva un'immagine ed esce (servono per le prove).
param([string]$Data, [string]$Screenshot, [ValidateRange(1, 1440)][int]$Minutes = 5, [ValidateRange(1, 600)][int]$Timeout = 60, [ValidateSet('', 'dark', 'light')][string]$ForceTheme, [ValidateSet('', 'bar', 'free')][string]$ForceMode, [string]$Collector = (Join-Path $PSScriptRoot 'quote.mjs'))
$ErrorActionPreference = 'Stop'
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Native {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string c, string n);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
  [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint f);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint c);
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr h, int i, int v);
  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint f);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  // Rettangolo della barra principale in pixel; null se non c'è (Esplora risorse in riavvio)
  public static int[] Taskbar() {
    RECT r; IntPtr t = FindWindow("Shell_TrayWnd", null);
    return t != IntPtr.Zero && GetWindowRect(t, out r) ? new[] { r.L, r.T, r.R, r.B } : null;
  }
  // Non prende il fuoco e non compare in Alt+Tab
  public static void NoActivate(IntPtr h) { SetWindowLong(h, -20, GetWindowLong(h, -20) | 0x08000000 | 0x80); }
  // La barra è visibile in quel punto? No se c'è sopra un'app a schermo intero
  public static bool TaskbarAt(int x, int y) {
    POINT p; p.X = x; p.Y = y;
    IntPtr t = FindWindow("Shell_TrayWnd", null);
    return t != IntPtr.Zero && GetAncestor(WindowFromPoint(p), 2) == t;
  }
  // Riporta la striscia sopra la barra, solo se la barra le è passata davanti
  public static void KeepAbove(IntPtr h) {
    IntPtr w = FindWindow("Shell_TrayWnd", null);
    if (w == IntPtr.Zero) return;
    // Limite: se le finestre si riordinano durante la scansione, GetWindow può girare in tondo
    for (int i = 0; i < 2000 && (w = GetWindow(w, 3)) != IntPtr.Zero; i++) if (w == h) return;
    SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x13);
  }
}
'@
[void][Native]::SetProcessDPIAware() # prima di WPF, altrimenti Windows ingrandisce la finestra sfocandola
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

$test = [bool]($Data -or $Screenshot)
$mutex = New-Object Threading.Mutex($false, 'Local\QuoteWidgetGdC')
if (-not $test) {
  try { $free = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $free = $true }
  if (-not $free) { exit } # già aperto
}

$stateDir = Join-Path $env:LOCALAPPDATA 'quote-widget'
$stateFile = Join-Path $stateDir 'stato.json'
$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'Widget quote.lnk'
$vbs = Join-Path $PSScriptRoot 'avvia.vbs'

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
  Title="Quote AI" SizeToContent="WidthAndHeight" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
  ResizeMode="NoResize" ShowInTaskbar="False" Topmost="True" ShowActivated="False" FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="13"
  UseLayoutRounding="True">
  <Border x:Name="Card" CornerRadius="8" BorderThickness="1" Padding="17,15,17,11">
    <StackPanel>
      <StackPanel x:Name="Body" Orientation="Horizontal" HorizontalAlignment="Center"/>
      <TextBlock x:Name="Note" FontSize="11" HorizontalAlignment="Center" Visibility="Collapsed"/>
    </StackPanel>
  </Border>
</Window>
'@
$win = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $xaml))
$card = $win.FindName('Card'); $body = $win.FindName('Body'); $note = $win.FindName('Note')

# Striscia sulla barra: quasi trasparente (non del tutto, altrimenti il mouse la attraversa)
$bar = New-Object Windows.Window -Property @{ Title = 'Quote AI (barra)'; WindowStyle = 'None'; AllowsTransparency = $true; ResizeMode = 'NoResize'
  ShowInTaskbar = $false; ShowActivated = $false; Topmost = $true; SizeToContent = 'Width'; Background = 'Transparent'
  FontFamily = 'Segoe UI Variable Text, Segoe UI'; UseLayoutRounding = $true }
$pad = New-Object Windows.Controls.Border -Property @{ CornerRadius = 4; Margin = '4'; Padding = '8,0'; Background = '#01808080' }
$strip = New-Object Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal'; VerticalAlignment = 'Center' }
$pad.Child = $strip; $bar.Content = $pad
$pad.Add_MouseEnter({ $pad.Background = '#28808080' }); $pad.Add_MouseLeave({ $pad.Background = '#01808080' })

function Note($text) { # riga sotto gli anelli: solo quando c'è qualcosa da dire
  $note.Text = $text
  $note.Visibility = if ($text) { 'Visible' } else { 'Collapsed' }
  if ($script:shown) { $strip.Opacity = if ($text) { 0.5 } else { 1 } } # numeri sbiaditi = non aggiornati
  else { $strip.Children.Clear(); [void]$strip.Children.Add((Text $text $barC.text 12)) }
}

# Colori: seguono il tema delle app di Windows
$themes = @{
  dark  = @{ bg = '#202020'; line = '#3A3A3A'; text = '#FFFFFF'; dim = '#A8A8A8'; track = '#3C3C3C'; ok = '#6CB8F0'; warn = '#F0C35A'; bad = '#FF8F85' }
  light = @{ bg = '#F9F9F9'; line = '#DADADA'; text = '#1B1B1B'; dim = '#5F5F5F'; track = '#E0E0E0'; ok = '#0067C0'; warn = '#9A6700'; bad = '#C42B1C' }
}
$personalize = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
function Get-Theme { # tema delle app (pannello) e tema di sistema (barra) possono essere diversi
  if ($ForceTheme) { return "$ForceTheme $ForceTheme" }
  $v = Get-ItemProperty $personalize -ErrorAction SilentlyContinue
  (@($v.AppsUseLightTheme, $v.SystemUsesLightTheme) | ForEach-Object { if ($_ -eq 0) { 'dark' } else { 'light' } }) -join ' '
}
function Palette($name) {
  $p = @{}
  foreach ($k in $themes[$name].Keys) { $p[$k] = (New-Object Windows.Media.BrushConverter).ConvertFromString($themes[$name][$k]) }
  $p
}
function Set-Theme($names) {
  $script:theme = $names
  $script:c = Palette $names.Split(' ')[0]; $script:barC = Palette $names.Split(' ')[1]
  $script:barC.track = (New-Object Windows.Media.BrushConverter).ConvertFromString('#60808080')
  $card.Background = $script:c.bg; $card.BorderBrush = $script:c.line; $note.Foreground = $script:c.dim
}
Set-Theme (Get-Theme)

function Text($t, $color, $size) {
  $b = New-Object Windows.Controls.TextBlock
  $b.Text = $t; $b.Foreground = $color; $b.FontSize = $size; $b.HorizontalAlignment = 'Center'
  $b
}
$it = [Globalization.CultureInfo]::GetCultureInfo('it-IT')
function When($iso) { # quando si azzera: ora, con il giorno se manca più di 20 ore (come nelle statusline)
  if (-not $iso) { return '' }
  $t = ([DateTimeOffset]$iso).LocalDateTime
  if ($t -le (Get-Date)) { return 'azzerata' }
  if (($t - (Get-Date)).TotalHours -gt 20) { $t.ToString('ddd HH:mm', $it) } else { $t.ToString('HH:mm') }
}
function Left($w) { 100 - [Math]::Max(0, [Math]::Min(100, [int]$w.used)) } # i dati dicono l'usato, si mostra il rimanente
# Stesse soglie delle statusline (35% e 50% usato): giallo quando resta il 65% o meno, rosso dal 50% in giù
function Level($left) { if ($left -le 50) { $c.bad } elseif ($left -le 65) { $c.warn } else { $c.ok } }

# Anello di raggio $rad centrato in ($mid, $mid): traccia intera più l'arco di quanto resta, in senso orario dall'alto
function Add-Ring($canvas, $w, $rad, $thick, $mid) {
  $e = New-Object Windows.Shapes.Ellipse
  $e.Width = $e.Height = 2 * $rad + $thick; $e.StrokeThickness = $thick; $e.Stroke = $c.track
  [Windows.Controls.Canvas]::SetLeft($e, $mid - $rad - $thick / 2); [Windows.Controls.Canvas]::SetTop($e, $mid - $rad - $thick / 2)
  [void]$canvas.Children.Add($e)
  if (-not $w -or $w.disabled) { return }
  $left = Left $w
  if ($left -eq 100) { $e.Stroke = Level $left; return }
  if ($left -eq 0) { return }
  $a = 2 * [Math]::PI * $left / 100
  $arc = New-Object Windows.Media.ArcSegment
  $arc.Point = New-Object Windows.Point ($mid + $rad * [Math]::Sin($a)), ($mid - $rad * [Math]::Cos($a))
  $arc.Size = New-Object Windows.Size $rad, $rad
  $arc.SweepDirection = 'Clockwise'; $arc.IsLargeArc = $left -gt 50
  $fig = New-Object Windows.Media.PathFigure
  $fig.StartPoint = New-Object Windows.Point $mid, ($mid - $rad); $fig.Segments.Add($arc)
  $geo = New-Object Windows.Media.PathGeometry; $geo.Figures.Add($fig)
  $path = New-Object Windows.Shapes.Path
  $path.Data = $geo; $path.Stroke = Level $left; $path.StrokeThickness = $thick
  $path.StrokeStartLineCap = 'Round'; $path.StrokeEndLineCap = 'Round'
  [void]$canvas.Children.Add($path)
}

# La quota da mostrare in numero: i 7 giorni, altrimenti la prima attiva. Una finestra sospesa non conta
function Main-Window($windows) {
  $active = @($windows | Where-Object { $_ -and -not $_.disabled })
  $week = $active | Where-Object label -eq '7g' | Select-Object -First 1
  if ($week) { $week } else { $active | Select-Object -First 1 }
}
function Day-Time($t) { if ($t.Date -eq (Get-Date).Date) { $t.ToString('HH:mm') } else { $t.ToString('ddd HH:mm', $it) } }

# Un riquadro per gruppo di quote: anello esterno e numero = 7 giorni, anello interno = 5 ore
function Tile($name, $full, $windows, $readAt, $problem) {
  $five = $windows | Where-Object label -eq '5h' | Select-Object -First 1
  $week = $windows | Where-Object label -eq '7g' | Select-Object -First 1
  $main = Main-Window $windows
  $tile = New-Object Windows.Controls.StackPanel
  $tile.Width = 88; $tile.Background = 'Transparent' # trasparente ma sensibile al mouse, per il suggerimento
  $box = New-Object Windows.Controls.Grid
  $box.Width = $box.Height = 76
  $canvas = New-Object Windows.Controls.Canvas
  Add-Ring $canvas $week 33 6 38
  Add-Ring $canvas $five 24 4 38
  [void]$box.Children.Add($canvas)
  $num = Text $(if ($main) { [string](Left $main) } else { '?' }) $(if ($main -and (Left $main) -eq 0) { $c.bad } else { $c.text }) 17
  $num.FontWeight = 'SemiBold'; $num.VerticalAlignment = 'Center'
  [void]$box.Children.Add($num); [void]$tile.Children.Add($box)
  $n = Text $name $c.text 13; $n.Margin = '0,5,0,0'; $n.TextTrimming = 'CharacterEllipsis'
  [void]$tile.Children.Add($n)
  # Sotto il nome: un problema di lettura, le 5 ore finite, altrimenti quando si azzera il numero mostrato
  $sub = if ($problem -and $windows) { Text "dati $(Day-Time $readAt)" $c.warn 11 }
    elseif ($problem) { Text 'non letta' $c.warn 11 }
    elseif ($five -and -not $five.disabled -and (Left $five) -eq 0) { Text "5h: $(When $five.resets_at)" $c.bad 11 }
    elseif (-not $main) { Text 'sospesa' $c.warn 11 }
    elseif ($main.label -ne '7g') { Text "$($main.label): $(When $main.resets_at)" $c.dim 11 } # manca la settimana: si dice di quale durata è il numero
    else { Text (When $main.resets_at) $c.dim 11 }
  [void]$tile.Children.Add($sub)
  $tip = @($full)
  foreach ($w in @($five) + @($windows | Where-Object label -ne '5h')) {
    if (-not $w) { continue }
    $l = $w.label -replace '^5h', '5 ore' -replace '^7g', '7 giorni'
    $tip += if ($w.disabled) { "${l}: sospesa finché i 7 giorni sono esauriti" }
      else { "${l}: resta il $(Left $w)%" + $(if ($w.resets_at) { ', si azzera ' + ([DateTimeOffset]$w.resets_at).LocalDateTime.ToString('dddd d MMMM, HH:mm', $it) }) }
  }
  if ($problem) { $tip += "Ultima lettura non riuscita: $problem" }
  if ($readAt) { $tip += "Letto: $(Day-Time $readAt)" }
  $tile.ToolTip = $tip -join "`n"
  $tile
}

# Versione piccola per la barra: anelli a sinistra, nome e numero a destra
function Mini($name, $windows, $problem, $tip) {
  $c = $barC # le funzioni chiamate da qui vedono i colori della barra
  $five = $windows | Where-Object label -eq '5h' | Select-Object -First 1
  $week = $windows | Where-Object label -eq '7g' | Select-Object -First 1
  $main = Main-Window $windows
  $row = New-Object Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal'; Background = 'Transparent'; ToolTip = $tip }
  [Windows.Controls.ToolTipService]::SetPlacement($row, 'Top')
  if ($strip.Children.Count) { $row.Margin = '14,0,0,0' }
  $canvas = New-Object Windows.Controls.Canvas -Property @{ Width = 28; Height = 28; VerticalAlignment = 'Center' }
  Add-Ring $canvas $week 12.5 3 14
  Add-Ring $canvas $five 8 2.5 14
  $txt = New-Object Windows.Controls.StackPanel -Property @{ Margin = '7,0,0,0'; VerticalAlignment = 'Center' }
  $n = Text $name $c.dim 11
  $v = if (-not $main) { Text '?' $c.warn 12 }
    elseif ($five -and -not $five.disabled -and (Left $five) -eq 0) { Text '5h finite' $c.bad 12 }
    else { Text "$(if ($main.label -ne '7g') { $main.label + ' ' })$(Left $main)%" $(if ($problem) { $c.warn } elseif ((Left $main) -eq 0) { $c.bad } else { $c.text }) 12 }
  $v.FontWeight = 'SemiBold'
  foreach ($e in $n, $v) { $e.HorizontalAlignment = 'Left'; [void]$txt.Children.Add($e) }
  [void]$row.Children.Add($canvas); [void]$row.Children.Add($txt)
  $row
}
function Add-Quota($name, $full, $windows, $readAt, $problem) {
  $tile = Tile $name $full $windows $readAt $problem
  [void]$body.Children.Add($tile)
  [void]$strip.Children.Add((Mini $name $windows $problem $tile.ToolTip))
}

$script:last = @{}   # ultimo dato buono per provider: se una fonte fallisce resta visibile, segnato come vecchio
$script:stop = @{}   # fonti da non interrogare più (Claude, se /usage consumasse un turno di modello)
$script:shown = $null

function Render($d) {
  $script:shown = $d
  $body.Children.Clear(); $strip.Children.Clear()
  foreach ($p in $d.providers) {
    if ($p.ok) { $script:last[$p.id] = @{ groups = $p.groups; at = ([DateTimeOffset]$d.generated_at).LocalDateTime } }
    $old = $script:last[$p.id]
    $problem = if ($p.ok) { $null } elseif ($script:stop[$p.id]) { $script:stop[$p.id] } else { $p.error }
    if (-not $old) { Add-Quota $p.name $p.name @() $null $problem; continue }
    foreach ($g in $old.groups) {
      $name = if ($g.name) { $g.name } else { $p.name }
      $full = if ($g.name) { "$($p.name), $($g.name)" } else { $p.name }
      Add-Quota $name $full $g.windows $old.at $problem
    }
  }
  Note ''
}

# Il raccoglitore gira in un processo a parte; un timer guarda quando ha finito, così la finestra non si blocca mai
$script:proc = $null
function Start-Fetch {
  if ($Data -or $script:proc) { return }
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = 'node'
  $psi.Arguments = '"' + $Collector + '"'
  if ($script:stop.Count) { $psi.Arguments += ' --skip=' + ($script:stop.Keys -join ',') }
  $psi.WorkingDirectory = $PSScriptRoot
  $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true; $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
  try {
    $script:proc = [Diagnostics.Process]::Start($psi)
    $script:read = $script:proc.StandardOutput.ReadToEndAsync()
    $script:since = Get-Date
    if (-not $script:shown) { Note 'Leggo le quote…' }
    $poll.Start()
  } catch {
    if ($script:proc) { Stop-Fetch; $script:proc = $null }
    Note 'Raccolta non avviata: Node è installato?'
    if ($Screenshot) { Quit }
  }
}
function Stop-Fetch { # termina node e i suoi figli, senza attendere: la finestra non deve bloccarsi
  # Start-Process perché in PS 5.1 lo stderr di taskkill diventerebbe un'eccezione
  try { if (-not $script:proc.HasExited) { Start-Process "$env:WINDIR\System32\taskkill.exe" "/PID $($script:proc.Id) /T /F" -WindowStyle Hidden } } catch {}
}
$poll = New-Object Windows.Threading.DispatcherTimer
$poll.Interval = [TimeSpan]::FromMilliseconds(300)
$poll.Add_Tick({
  if (-not $script:read.IsCompleted) {
    if (((Get-Date) - $script:since).TotalSeconds -lt $Timeout) { return }
    # Bloccato: lo termina e riprova ogni $Timeout secondi; finché è vivo non parte un'altra raccolta
    if (-not ($script:late -and $script:proc.HasExited)) {
      Note 'Aggiornamento bloccato, riprovo'; $script:since = Get-Date; $script:late = $true
      Stop-Fetch; return
    }
    # Node è finito ma un suo figlio tiene aperta l'uscita: si abbandona la lettura, la prossima raccolta riparte pulita
  }
  $poll.Stop()
  $again = $false
  try {
    if (-not $script:late) {
      $d = $script:read.Result | ConvertFrom-Json
      # Prima di tutto: la sospensione di una fonte vale anche se la risposta è troppo vecchia per mostrarla
      foreach ($p in $d.providers) { if ($p.stop) { $script:stop[$p.id] = $p.error } }
      # PC sospeso tra la raccolta e la lettura: dato vecchio, si rifà
      $again = ([DateTimeOffset]::Now - [DateTimeOffset]$d.generated_at).TotalMinutes -gt $Minutes
      if (-not $again) { Render $d }
    }
  } catch { Note 'Aggiornamento fallito' }
  $script:proc.Dispose(); $script:proc = $null; $script:late = $false
  if ($again) { Start-Fetch }
  elseif ($Screenshot) { Save-Shot; Quit }
})

function Save-Shot {
  $w = if ($script:mode -eq 'bar') { $bar } else { $win }
  $w.Dispatcher.Invoke([Action]{}, 'ApplicationIdle') # lascia finire il disegno
  $w.UpdateLayout()
  $bmp = New-Object Windows.Media.Imaging.RenderTargetBitmap(([int]$w.ActualWidth * 2), ([int]$w.ActualHeight * 2), 192, 192, [Windows.Media.PixelFormats]::Pbgra32)
  $bmp.Render($w)
  $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
  $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
  $fs = [IO.File]::Create($Screenshot); $enc.Save($fs); $fs.Close()
}

# Modo (barra o finestra), posizione e "sempre in primo piano" della finestra si ricordano tra un avvio e l'altro
function Save-State {
  if ($test) { return }
  try {
    [void](New-Item -ItemType Directory -Force $stateDir)
    @{ mode = $script:mode; left = $script:free.left; top = $script:free.top; topmost = $script:free.topmost } | ConvertTo-Json | Set-Content -LiteralPath $stateFile -Encoding UTF8
  } catch {} # disco pieno o file bloccato: si perde solo la posizione
}
# WPF misura in unità logiche, Windows in pixel: $k è la scala del monitor principale
$k = [Windows.Forms.Screen]::PrimaryScreen.Bounds.Width / [Windows.SystemParameters]::PrimaryScreenWidth
function HeadPoint($left, $top) { New-Object Drawing.Point ([int](($left + 60) * $k)), ([int](($top + 20) * $k)) }
function Test-OnScreen($left, $top) { # tra schermi sfalsati ci sono zone vuote: l'intestazione deve cadere su un monitor vero
  $pt = HeadPoint $left $top
  [bool]([Windows.Forms.Screen]::AllScreens | Where-Object { $_.Bounds.Contains($pt) })
}
$area = [Windows.SystemParameters]::WorkArea
$script:mode = 'bar'
$script:free = @{ left = $area.Right - 388 - 16; top = $area.Top + 16; topmost = $true } # 388 = larghezza con 4 anelli
if ((Test-Path -LiteralPath $stateFile) -and -not $test) {
  try {
    $s = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
    if ($s.mode -eq 'free') { $script:mode = 'free' }
    if ($s.topmost -is [bool]) { $script:free.topmost = $s.topmost }
    if ($null -ne $s.left -and $null -ne $s.top -and (Test-OnScreen ([double]$s.left) ([double]$s.top))) { $script:free.left = [double]$s.left; $script:free.top = [double]$s.top }
  } catch {} # stato illeggibile: si parte dalla barra
}
if ($ForceMode) { $script:mode = $ForceMode }

function Place-Bar { # all'estremità sinistra della barra del monitor principale, alta quanto lei
  $r = [Native]::Taskbar()
  if (-not $r) { return $false }
  $bar.Left = $r[0] / $k + 8; $bar.Top = $r[1] / $k; $bar.Height = ($r[3] - $r[1]) / $k
  # Si guarda appena a destra della striscia se lì si vede ancora la barra
  [Native]::TaskbarAt([int](($bar.Left + $bar.ActualWidth + 6) * $k), [int](($r[1] + $r[3]) / 2))
}
$guard = New-Object Windows.Threading.DispatcherTimer
$guard.Interval = [TimeSpan]::FromMilliseconds(250)
$guard.Add_Tick({
  if (Place-Bar) {
    if (-not $bar.IsVisible) { $bar.Show() }
    if (-not $menu.IsOpen) { [Native]::KeepAbove($barHandle) }
  } else { # via anche il pannello, che altrimenti resterebbe sospeso sul desktop
    if ($bar.IsVisible) { $bar.Hide() }
    if ($win.IsVisible) { $win.Hide() }
  }
})

function Place-Free { # la finestra intera deve stare sul suo monitor; se quel monitor non c'è più, torna su quello principale
  $l = $script:free.left; $t = $script:free.top
  $w = if ($win.ActualWidth) { $win.ActualWidth } else { 388 }
  if (-not (Test-OnScreen $l $t)) { $a = [Windows.SystemParameters]::WorkArea; $l = $a.Right - $w - 16; $t = $a.Top + 16 }
  $b = [Windows.Forms.Screen]::FromPoint((HeadPoint $l $t)).Bounds
  $win.Left = [Math]::Max($b.Left / $k, [Math]::Min($l, $b.Right / $k - $w)); $win.Top = $t
}
function Set-Mode($m) {
  $script:mode = $m
  $win.Hide()
  if ($m -eq 'bar') {
    $win.Topmost = $true; $menu.Placement = 'Top'
    if ((Place-Bar) -or $test) { $bar.Show() } # se la barra è coperta ci pensa $guard quando torna
    if (-not $Screenshot) { $guard.Start() } # nelle immagini di prova il widget vero coprirebbe la barra
  } else {
    $guard.Stop(); $bar.Hide(); $menu.Placement = 'MousePoint'
    $win.Topmost = $script:free.topmost
    Place-Free; $win.Show()
  }
}
function Toggle-Panel {
  if ($win.IsVisible) { $win.Hide(); return }
  $win.Left = $bar.Left; $win.Top = -10000; $win.Show(); $win.UpdateLayout() # l'altezza si conosce solo dopo il disegno
  $win.Top = $bar.Top - $win.ActualHeight - 8
  [void]$win.Activate()
}
function Quit { $guard.Stop(); if ($script:proc) { Stop-Fetch }; $app.Shutdown() }

function Test-Startup { # attivo solo se il collegamento punta a questa copia del progetto
  try { (Test-Path -LiteralPath $startup) -and (New-Object -ComObject WScript.Shell).CreateShortcut($startup).Arguments -eq "`"$vbs`"" } catch { $false }
}
function Refresh-Now { if (-not $script:proc) { $script:stop.Clear(); Start-Fetch } } # a mano si riprova anche una fonte sospesa
$menu = New-Object Windows.Controls.ContextMenu
function MenuItem($text, $action, $checked) {
  $m = New-Object Windows.Controls.MenuItem
  $m.Header = $text
  if ($null -ne $checked) { $m.IsCheckable = $true; $m.IsChecked = $checked }
  $m.Add_Click($action); [void]$menu.Items.Add($m)
  $m
}
[void](MenuItem 'Aggiorna ora' { Refresh-Now })
$mBar = MenuItem 'Nella barra delle applicazioni' { Set-Mode $(if ($this.IsChecked) { 'bar' } else { 'free' }); Save-State } $true
$mTop = MenuItem 'Finestra sempre in primo piano' { $script:free.topmost = $win.Topmost = $this.IsChecked; Save-State } $true
$mStart = MenuItem 'Avvia con Windows' {
  try {
    if ($this.IsChecked) {
      $l = (New-Object -ComObject WScript.Shell).CreateShortcut($startup)
      $l.TargetPath = "$env:WINDIR\System32\wscript.exe"; $l.Arguments = "`"$vbs`""; $l.WorkingDirectory = $PSScriptRoot; $l.Save()
    } elseif (Test-Path -LiteralPath $startup) { Remove-Item -LiteralPath $startup }
  } catch {}
  $this.IsChecked = Test-Startup # la spunta dice com'è davvero
} $false
[void](MenuItem 'Chiudi' { Quit })
$menu.Add_Opened({
  $mBar.IsChecked = $script:mode -eq 'bar'; $mTop.IsEnabled = $script:mode -eq 'free'
  $mTop.IsChecked = $script:free.topmost; $mStart.IsChecked = Test-Startup
  # La striscia non prende mai il fuoco: senza questo il menu resterebbe aperto cliccando altrove
  if ($script:mode -eq 'bar' -and -not $win.IsVisible) { [void][Native]::SetForegroundWindow($barHandle) }
})
$win.ContextMenu = $menu; $pad.ContextMenu = $menu

$pad.Add_MouseLeftButtonUp({ Toggle-Panel })
$win.Add_SizeChanged({ if ($script:mode -eq 'free') { Place-Free } }) # un gruppo in più allarga la finestra
$win.Add_Deactivated({ if ($script:mode -eq 'bar' -and -not $menu.IsOpen) { $win.Hide() } })
$win.Add_MouseLeftButtonDown({
  if ($script:mode -ne 'free') { return }
  try { $win.DragMove() } catch {} # fallisce se il tasto è già rilasciato
  $script:free.left = $win.Left; $script:free.top = $win.Top; Save-State
})
foreach ($x in $win, $bar) { $x.Add_Closing({ if (-not $app.Dispatcher.HasShutdownStarted) { $_.Cancel = $true; Quit } }) } # Alt+F4 chiude tutto

$themeTimer = New-Object Windows.Threading.DispatcherTimer # segue il cambio di tema mentre è aperto
$themeTimer.Interval = [TimeSpan]::FromSeconds(3)
$themeTimer.Add_Tick({
  $now = Get-Theme
  if ($now -ne $script:theme) { # ridisegna, ma conserva l'avviso: i dati non sono diventati più freschi
    $msg = $note.Text; Set-Theme $now
    if ($script:shown) { Render $script:shown }
    Note $msg
  }
  # Monitor scollegato con la finestra sopra (non mentre la si trascina)
  if ($script:mode -eq 'free' -and [Windows.Forms.Control]::MouseButtons -eq 'None' -and -not (Test-OnScreen $win.Left $win.Top)) { Place-Free }
})
$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMinutes($Minutes)
$timer.Add_Tick({ Start-Fetch })

$app = New-Object Windows.Application
$app.ShutdownMode = 'OnExplicitShutdown'
$app.Add_Startup({
  $script:barHandle = (New-Object Windows.Interop.WindowInteropHelper $bar).EnsureHandle()
  [Native]::NoActivate($barHandle)
  Set-Mode $script:mode
  if ($Data) {
    Render (Get-Content -LiteralPath $Data -Raw -Encoding UTF8 | ConvertFrom-Json)
    if ($Screenshot) { Save-Shot; Quit }
  } else { Start-Fetch; $timer.Start(); $themeTimer.Start() }
})
[void]$app.Run()
