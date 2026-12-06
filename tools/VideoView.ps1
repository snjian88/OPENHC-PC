# VideoView.ps1 - 自绘 H.264 画面面板（ffmpeg 解码成 BGRA 原始帧）+ 鼠标映射触摸
# 由 WirelessSim.ps1 点源加载（在 VideoInput.ps1 之后，会覆盖 Start-Ffplay/Stop-Ffplay/Poll-Mouse）

$script:VideoViewSource = @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

public class RawVideoPanel : Control
{
    private int vw, vh;
    private readonly object sync = new object();
    private byte[] frameBuf;
    private byte[] displayBuf;
    private Bitmap bitmap;
    private TcpListener listener;
    private Thread thread;
    private volatile bool running;
    private volatile bool hasFrame;
    public long Frames;

    public event Action<int, int, int> TouchEvent;

    public RawVideoPanel(int width, int height)
    {
        vw = width; vh = height;
        frameBuf = new byte[width * height * 4];
        displayBuf = new byte[width * height * 4];
        bitmap = new Bitmap(width, height, PixelFormat.Format32bppRgb);
        DoubleBuffered = true;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer, true);
        BackColor = Color.Black;
    }

    public void StartListen(int port)
    {
        StopListen();
        running = true;
        try
        {
            listener = new TcpListener(IPAddress.Loopback, port);
            listener.Start();
        }
        catch (Exception) { listener = null; return; }
        thread = new Thread(Loop) { IsBackground = true, Name = "video-reader" };
        thread.Start();
    }

    public void StopListen()
    {
        running = false;
        try { if (listener != null) listener.Stop(); } catch { }
        listener = null;
        hasFrame = false;
        try { if (thread != null && thread.IsAlive) thread.Join(500); } catch { }
        thread = null;
        Invalidate();
    }

    private void Loop()
    {
        while (running)
        {
            TcpClient client = null;
            try
            {
                if (listener == null) break;
                client = listener.AcceptTcpClient();
                client.NoDelay = true;
                NetworkStream s = client.GetStream();
                int need = vw * vh * 4;
                while (running)
                {
                    int got = 0;
                    while (got < need)
                    {
                        int n = s.Read(frameBuf, got, need - got);
                        if (n <= 0) throw new IOException("eof");
                        got += n;
                    }
                    lock (sync)
                    {
                        Buffer.BlockCopy(frameBuf, 0, displayBuf, 0, need);
                        hasFrame = true;
                    }
                    Frames++;
                    try { BeginInvoke(new Action(Invalidate)); } catch { }
                }
            }
            catch { Thread.Sleep(150); }
            finally { try { if (client != null) client.Close(); } catch { } }
        }
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        if (!hasFrame) { e.Graphics.Clear(Color.Black); return; }
        lock (sync)
        {
            BitmapData d = bitmap.LockBits(new Rectangle(0, 0, vw, vh), ImageLockMode.WriteOnly, PixelFormat.Format32bppRgb);
            Marshal.Copy(displayBuf, 0, d.Scan0, vw * vh * 4);
            bitmap.UnlockBits(d);
        }
        e.Graphics.InterpolationMode = InterpolationMode.Bilinear;
        e.Graphics.PixelOffsetMode = PixelOffsetMode.HighSpeed;
        e.Graphics.DrawImage(bitmap, ClientRectangle);
    }

    public int VideoWidth { get { return vw; } }
    public int VideoHeight { get { return vh; } }

    public void SetVideoSize(int width, int height)
    {
        if (width <= 0 || height <= 0) return;
        lock (sync)
        {
            vw = width; vh = height;
            frameBuf = new byte[width * height * 4];
            displayBuf = new byte[width * height * 4];
            try { bitmap.Dispose(); } catch { }
            bitmap = new Bitmap(width, height, PixelFormat.Format32bppRgb);
            hasFrame = false;
        }
        Invalidate();
    }

    public void SaveSnapshot(string path)
    {
        try
        {
            Bitmap b = new Bitmap(vw, vh, PixelFormat.Format32bppRgb);
            lock (sync)
            {
                BitmapData d = b.LockBits(new Rectangle(0, 0, vw, vh), ImageLockMode.WriteOnly, PixelFormat.Format32bppRgb);
                Marshal.Copy(displayBuf, 0, d.Scan0, vw * vh * 4);
                b.UnlockBits(d);
            }
            b.Save(path, ImageFormat.Png);
            b.Dispose();
        }
        catch { }
    }

    private void RaiseTouch(int action)
    {
        if (Width <= 0 || Height <= 0) return;
        Point p = PointToClient(Cursor.Position);
        int x = (int)((long)p.X * vw / Width);
        int y = (int)((long)p.Y * vh / Height);
        if (x < 0) x = 0; if (x >= vw) x = vw - 1;
        if (y < 0) y = 0; if (y >= vh) y = vh - 1;
        Action<int, int, int> h = TouchEvent;
        if (h != null) h(action, x, y);
    }

    public event Action<int> WheelEvent;

    protected override void OnMouseWheel(MouseEventArgs e)
    {
        Action<int> h = WheelEvent;
        if (h != null) h(e.Delta);
        base.OnMouseWheel(e);
    }

    private bool down;
    protected override void OnMouseDown(MouseEventArgs e) { down = true; RaiseTouch(0); base.OnMouseDown(e); }
    protected override void OnMouseMove(MouseEventArgs e) { if (down) RaiseTouch(1); base.OnMouseMove(e); }
    protected override void OnMouseUp(MouseEventArgs e) { down = false; RaiseTouch(2); base.OnMouseUp(e); }

    protected override void Dispose(bool disposing)
    {
        if (disposing) { StopListen(); try { bitmap.Dispose(); } catch { } }
        base.Dispose(disposing);
    }
}
'@

if (-not ('RawVideoPanel' -as [type])) {
    Add-Type -TypeDefinition $script:VideoViewSource -ReferencedAssemblies @(
        'System.Windows.Forms', 'System.Drawing', 'System.Net.Sockets', 'System.Core'
    ) -ErrorAction Stop
}

function Get-FfmpegPath {
    foreach ($p2 in @(
            (Join-Path $Root 'tools\ffmpeg\ffmpeg.exe'),
            (Join-Path $Root 'tools\ffmpeg\bin\ffmpeg.exe'))) {
        if (Test-Path $p2) { return $p2 }
    }
    return $null
}

# 覆盖 VideoInput.ps1 里的 ffplay 版本
function Start-Ffplay {
    $ff = Get-FfmpegPath
    if (-not $ff) {
        Write-Log2 '未找到 ffmpeg.exe，画面无法显示（视频仍写入 data\video.h264）' 'Yellow'
        return
    }
    if ($script:ffmpeg -and -not $script:ffmpeg.HasExited) { return }
    if ($script:videoPanel) { $script:panelPort = Get-FreePort; $script:videoPanel.StartListen($script:panelPort) }
    $argLine = '-hide_banner -loglevel warning -fflags nobuffer -flags low_delay ' +
               '-probesize 32 -analyzeduration 0 -f h264 -i tcp://127.0.0.1:' + $script:videoPort + ' ' +
               '-f rawvideo -pix_fmt bgra -fps_mode passthrough tcp://127.0.0.1:' + $script:panelPort
    $script:ffmpegArgs = $argLine
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ff
    $psi.Arguments = $argLine
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    try {
        $script:ffmpeg = [System.Diagnostics.Process]::Start($psi)
        $script:ffmpeg.BeginErrorReadLine()
        Write-Log2 ('画面解码器已启动：' + $ff) 'Green'
        Write-Log2 ('ffmpeg 参数：' + $argLine) 'DarkGray'
    } catch {
        Write-Log2 ('启动 ffmpeg 失败: ' + $_.Exception.Message) 'Red'
    }
}

function Show-FfmpegError {
    if (-not $script:ffmpeg) { return }
    try {
        if ($script:ffmpeg.HasExited) {
            $err = $script:ffmpeg.StandardError.ReadToEnd()
            if ($err) {
                $tail = ($err -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' | '
                Write-Log2 ('ffmpeg 错误: ' + $tail) 'Red'
            }
        }
    } catch { }
}

function Stop-Ffplay {
    if ($script:ffmpeg) {
        try { if (-not $script:ffmpeg.HasExited) { $script:ffmpeg.Kill() } } catch { }
        try { $script:ffmpeg.Dispose() } catch { }
        $script:ffmpeg = $null
    }
    if ($script:videoPanel) { try { $script:videoPanel.StopListen() } catch { } }
}

# 鼠标由 RawVideoPanel 自己映射，这里不再轮询
function Poll-Mouse { }
