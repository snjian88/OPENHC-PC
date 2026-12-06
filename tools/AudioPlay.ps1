# AudioPlay.ps1 - 手机音频在电脑上播放（waveOut 流式）+ WAV 落盘
# 由 WirelessSim.ps1 点源加载

$script:AudioPlaySource = @'
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Threading;

public class AudioPlayer
{
    [StructLayout(LayoutKind.Sequential)]
    struct WAVEFORMATEX
    {
        public ushort wFormatTag, nChannels;
        public uint nSamplesPerSec, nAvgBytesPerSec;
        public ushort nBlockAlign, wBitsPerSample, cbSize;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct WAVEHDR
    {
        public IntPtr lpData; public uint dwBufferLength, dwBytesRecorded, dwUser, dwFlags;
        public uint dwLoops; public IntPtr lpNext, reserved;
    }

    [DllImport("winmm.dll")] static extern int waveOutOpen(out IntPtr h, uint dev, ref WAVEFORMATEX fmt, IntPtr cb, IntPtr inst, uint flags);
    [DllImport("winmm.dll")] static extern int waveOutPrepareHeader(IntPtr h, IntPtr hdr, int size);
    [DllImport("winmm.dll")] static extern int waveOutWrite(IntPtr h, IntPtr hdr, int size);
    [DllImport("winmm.dll")] static extern int waveOutReset(IntPtr h);
    [DllImport("winmm.dll")] static extern int waveOutClose(IntPtr h);
    [DllImport("winmm.dll")] static extern int waveOutUnprepareHeader(IntPtr h, IntPtr hdr, int size);

    private TcpListener listener;
    private Thread thread;
    private volatile bool running;
    private IntPtr hwo = IntPtr.Zero;
    private IntPtr fmtPtr = IntPtr.Zero;
    public int SampleRate = 48000;
    public int Channels = 2;
    public int Bits = 16;
    public long BytesPlayed;
    public volatile bool Connected;
    public string LastError = "";
    public int ActualPort = 0;
    public long Packets;
    public volatile bool Muted;
    public int Volume = 100;
    private string wavPath;
    private FileStream wavFs;
    private long wavDataBytes;
    private const int BufSize = 16384;

    public void StartListen(int port, string wavFile)
    {
        wavPath = wavFile;
        running = true;
        try { listener = new TcpListener(IPAddress.Loopback, port); listener.Start(); ActualPort = ((IPEndPoint)listener.LocalEndpoint).Port; }
        catch { listener = null; return; }
        thread = new Thread(Loop) { IsBackground = true, Name = "audio-play" };
        thread.Start();
    }

    public void SetFormat(int rate, int channels, int bits)
    {
        try { if (hwo != IntPtr.Zero) { waveOutReset(hwo); waveOutClose(hwo); hwo = IntPtr.Zero; } } catch { }
        SampleRate = rate; Channels = channels; Bits = bits;
    }

    public void StartConnect(int port, string wavFile)
    {
        wavPath = wavFile;
        running = true;
        thread = new Thread(() => {
            while (running)
            {
                TcpClient c = null;
                try
                {
                    c = new TcpClient();
                    c.Connect(IPAddress.Loopback, port);
                    c.NoDelay = true;
                    Connected = true; LastError = "";
                    OpenWaveOut(); OpenWav();
                    ReadLoop(c);
                }
                catch (Exception ex) { Connected = false; LastError = ex.GetType().Name; Thread.Sleep(300); }
                finally { try { if (c != null) c.Close(); } catch { } }
            }
            CloseWav();
        }) { IsBackground = true, Name = "audio-conn" };
        thread.Start();
    }

    private void ReadLoop(TcpClient client)
    {
        var s = client.GetStream();
        var buf = new byte[BufSize];
        while (running)
        {
            int got = 0;
            while (got < BufSize)
            {
                int n = s.Read(buf, got, BufSize - got);
                if (n <= 0) throw new IOException("eof");
                got += n;
            }
            Packets++; BytesPlayed += got;
            if (wavFs != null) { try { wavFs.Write(buf, 0, got); wavDataBytes += got; wavFs.Flush(); } catch { } }
            if (!Muted) Play(buf, got);
        }
    }

    public void Stop()
    {
        running = false;
        try { if (listener != null) listener.Stop(); } catch { }
        try { if (thread != null && thread.IsAlive) thread.Join(400); } catch { }
        try { if (hwo != IntPtr.Zero) { waveOutReset(hwo); waveOutClose(hwo); hwo = IntPtr.Zero; } } catch { }
        CloseWav();
    }

    private void OpenWaveOut()
    {
        if (hwo != IntPtr.Zero) return;
        var fmt = new WAVEFORMATEX
        {
            wFormatTag = 1, nChannels = (ushort)Channels, nSamplesPerSec = (uint)SampleRate,
            wBitsPerSample = (ushort)Bits,
            nBlockAlign = (ushort)(Channels * Bits / 8),
            nAvgBytesPerSec = (uint)(SampleRate * Channels * Bits / 8),
            cbSize = 0
        };
        fmtPtr = Marshal.AllocHGlobal(Marshal.SizeOf(fmt));
        Marshal.StructureToPtr(fmt, fmtPtr, false);
        int rc = waveOutOpen(out hwo, 0, ref fmt, IntPtr.Zero, IntPtr.Zero, 0);
        if (rc != 0) { hwo = IntPtr.Zero; }
    }

    private void OpenWav()
    {
        if (wavFs != null) return;
        try
        {
            wavFs = new FileStream(wavPath, FileMode.Create, FileAccess.Write, FileShare.Read);
            wavFs.Write(new byte[44], 0, 44);
            wavDataBytes = 0;
        }
        catch { wavFs = null; }
    }

    private void CloseWav()
    {
        if (wavFs == null) return;
        try
        {
            wavFs.Position = 0;
            var w = new BinaryWriter(wavFs);
            w.Write(new byte[] { (byte)'R', (byte)'I', (byte)'F', (byte)'F' });
            w.Write((uint)(36 + wavDataBytes));
            w.Write(new byte[] { (byte)'W', (byte)'A', (byte)'V', (byte)'E' });
            w.Write(new byte[] { (byte)'f', (byte)'m', (byte)'t', (byte)' ' });
            w.Write((uint)16); w.Write((ushort)1); w.Write((ushort)Channels);
            w.Write((uint)SampleRate); w.Write((uint)(SampleRate * Channels * Bits / 8));
            w.Write((ushort)(Channels * Bits / 8)); w.Write((ushort)Bits);
            w.Write(new byte[] { (byte)'d', (byte)'a', (byte)'t', (byte)'a' });
            w.Write((uint)wavDataBytes);
            w.Flush(); wavFs.Flush();
            wavFs.Dispose();
        }
        catch { }
        wavFs = null;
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
                Connected = true; LastError = "";
                OpenWaveOut();
                OpenWav();
                var s = client.GetStream();
                var buf = new byte[BufSize];
                while (running)
                {
                    int got = 0;
                    while (got < BufSize)
                    {
                        int n = s.Read(buf, got, BufSize - got);
                        if (n <= 0) throw new IOException("eof");
                        got += n;
                    }
                    Packets++;
                    BytesPlayed += got;
                    if (wavFs != null) { try { wavFs.Write(buf, 0, got); wavDataBytes += got; wavFs.Flush(); } catch { } }
                    if (!Muted) Play(buf, got);
                }
            }
            catch { Thread.Sleep(150); }
            finally { Connected = false; try { if (client != null) client.Close(); } catch { } }
        }
        CloseWav();
    }

    private void Play(byte[] data, int len)
    {
        if (hwo == IntPtr.Zero) OpenWaveOut();
        if (hwo == IntPtr.Zero) return;
        byte[] outData = data;
        if (Volume < 100)
        {
            outData = new byte[len];
            for (int i = 0; i + 1 < len; i += 2)
            {
                short v = (short)(data[i] | (data[i + 1] << 8));
                int scaled = v * Volume / 100;
                if (scaled > 32767) scaled = 32767; if (scaled < -32768) scaled = -32768;
                outData[i] = (byte)(scaled & 0xFF); outData[i + 1] = (byte)((scaled >> 8) & 0xFF);
            }
        }
        IntPtr hdr = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(WAVEHDR)));
        IntPtr dataPtr = Marshal.AllocHGlobal(len);
        Marshal.Copy(outData, 0, dataPtr, len);
        var h = new WAVEHDR { lpData = dataPtr, dwBufferLength = (uint)len, dwFlags = 0x00000004 /*WHDR_BEGINLOOP?*/ };
        h.dwFlags = 0;
        Marshal.StructureToPtr(h, hdr, false);
        waveOutPrepareHeader(hwo, hdr, Marshal.SizeOf(typeof(WAVEHDR)));
        waveOutWrite(hwo, hdr, Marshal.SizeOf(typeof(WAVEHDR)));
        // 等待播放完成（简单节流，比真实时间略长）
        int ms = (int)((long)len * 1000 / (SampleRate * Channels * Bits / 8));
        Thread.Sleep(Math.Max(5, ms));
        waveOutUnprepareHeader(hwo, hdr, Marshal.SizeOf(typeof(WAVEHDR)));
        Marshal.FreeHGlobal(dataPtr);
        Marshal.FreeHGlobal(hdr);
    }
}
'@

if (-not ('AudioPlayer' -as [type])) {
    Load-NativeType 'OpenHcAudio' $script:AudioPlaySource @('System.Net.Sockets','System.Core')
}

$script:audioPlayer = $null
$script:audioPort = 38552

function Start-AudioPlay {
    if ($script:audioPlayer) { try { $script:audioPlayer.Stop() } catch { } }
    try {
        $script:audioPlayer = New-Object AudioPlayer
        $wav = Join-Path $DataDir 'audio.wav'
        $script:audioPlayer.StartListen(0, $wav)
        $script:audioPlayer.ActualPort | Out-Null
        Start-Sleep -Milliseconds 80
        $script:audioPort = $script:audioPlayer.ActualPort
        Write-Log2 ('音频播放器监听端口 ' + $script:audioPort) 'Cyan'
        if ($script:bridge -and -not $script:bridge.HasExited) {
            Write-Log2 ('AUDIO_PORT 请求端口 ' + $script:audioPort) 'DarkGray'
            $ap2 = -1
            foreach ($ln in (Invoke-Bridge ('AUDIO_PORT ' + $script:audioPort))) {
                if ($ln -like 'AUDIO_CONNECT=*') { Write-Log2 ('桥已连向音频端口 ' + $ln.Substring(14)) 'Cyan' }
                elseif ($ln) { Handle-BridgeLine $ln }
            }
            if ($ap2 -gt 0) { $script:audioPort = $ap2 }
            $script:audioPlayer.StartConnect($script:audioPort, $wav)
        }
        Write-Log2 ('音频播放器已启动（' + $script:audioPort + ' → ' + $wav + '）') 'Green'
    } catch { Write-Log2 ('音频播放器启动失败: ' + $_.Exception.Message) 'Red' }
}

function Stop-AudioPlay {
    if ($script:audioPlayer) {
        try { $script:audioPlayer.Stop() } catch { }
        $script:audioPlayer = $null
    }
}

function Toggle-Mute {
    if (-not $script:audioPlayer) { return }
    $script:audioPlayer.Muted = -not $script:audioPlayer.Muted
    if ($script:btnMute) { $script:btnMute.Text = if ($script:audioPlayer.Muted) { '取消静音' } else { '静音' } }
    Write-Log2 ('音频' + $(if ($script:audioPlayer.Muted) { '已静音' } else { '已恢复' })) 'Cyan'
}

function Set-AudioVolume {
    param([int]$Percent)
    if (-not $script:audioPlayer) { return }
    $script:audioPlayer.Volume = [Math]::Max(0, [Math]::Min(100, $Percent))
    Write-Log2 ('音量 ' + $script:audioPlayer.Volume + '%') 'Cyan'
}

# ---------------- 改用 ffplay 流式播放（替代手写 waveOut，避免断续/反压） ----------------
$script:ffplayAudio = $null
$script:audioFmt = @{ rate = 48000; channels = 2; bits = 16 }

function Get-PlayPort {
    try {
        $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $l.Start(); $p = $l.LocalEndpoint.Port; $l.Stop(); return $p
    } catch { return 0 }
}

function Start-AudioPlay {
    Stop-AudioPlay
    $ff = $null
    foreach ($cand in @((Join-Path $Root 'tools\ffmpeg\bin\ffplay.exe'), (Join-Path $Root 'tools\ffmpeg\ffplay.exe'))) {
        if (Test-Path $cand) { $ff = $cand; break }
    }
    if (-not $ff) { Write-Log2 '未找到 ffplay.exe，音频无法播放' 'Yellow'; return }
    $script:audioPort = Get-PlayPort
    if ($script:audioPort -le 0) { Write-Log2 '音频端口分配失败' 'Red'; return }
    $r = $script:audioFmt.rate; $c = $script:audioFmt.channels
    $layout = if ($c -eq 1) { 'mono' } else { 'stereo' }
    $argLine = '-hide_banner -loglevel warning -nodisp -autoexit -f s16le -ch_layout ' + $layout + ' -ar ' + $r + ' tcp://127.0.0.1:' + $script:audioPort + '?listen=1'
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ff
    $psi.Arguments = $argLine
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardError = $true
    try {
        $script:ffplayAudio = [System.Diagnostics.Process]::Start($psi)
        Start-Sleep -Milliseconds 250
        Write-Log2 ('音频播放器已启动（ffplay，端口 ' + $script:audioPort + '，' + $r + 'Hz/' + $c + 'ch/s16）') 'Green'
        if ($script:bridge -and -not $script:bridge.HasExited) {
            foreach ($ln in (Invoke-Bridge ('AUDIO_PORT ' + $script:audioPort))) {
                if ($ln -like 'AUDIO_CONNECT=*') { Write-Log2 ('桥已连向音频端口 ' + $ln.Substring(14)) 'Cyan' }
                elseif ($ln -like 'AUDIO_LISTEN=*') { Write-Log2 ('桥音频端口 ' + $ln.Substring(14)) 'Cyan' }
                elseif ($ln) { Handle-BridgeLine $ln }
            }
        }
    } catch { Write-Log2 ('音频播放器启动失败: ' + $_.Exception.Message) 'Red' }
}

function Stop-AudioPlay {
    if ($script:ffplayAudio) {
        try { if (-not $script:ffplayAudio.HasExited) { $script:ffplayAudio.Kill() } } catch { }
        try { $script:ffplayAudio.Dispose() } catch { }
        $script:ffplayAudio = $null
    }
    if ($script:audioPlayer) { try { $script:audioPlayer.Stop() } catch { }; $script:audioPlayer = $null }
}

function Toggle-Mute {
    if (-not $script:ffplayAudio -or $script:ffplayAudio.HasExited) { return }
    try {
        $script:audioMuted = -not $script:audioMuted
        $script:ffplayAudio.StandardInput.Write('m')
        $script:ffplayAudio.StandardInput.Flush()
        if ($script:btnMute) { $script:btnMute.Text = if ($script:audioMuted) { '取消静音' } else { '静音' } }
        Write-Log2 ('音频' + $(if ($script:audioMuted) { '已静音' } else { '已恢复' })) 'Cyan'
    } catch { Write-Log2 ('静音切换失败: ' + $_.Exception.Message) 'Red' }
}

function Set-AudioVolume {
    param([int]$Percent)
    # ffplay 无音量参数，保留接口（后续可用系统音量控制）
}