# NativeBt.ps1 - 通用 Win32 蓝牙 RFCOMM 层（两槽：监听/连接各自独立，含 SDP 发布）
# 用法: . "$PSScriptRoot\NativeBt.ps1"   然后调用 [BtNative]::xxx
# 仅支持 64 位 PowerShell（结构体偏移按 x64 硬编码）

$script:NativeBtSource = @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class BtNative {
    const int AF_BTH = 32, SOCK_STREAM = 1, BTHPROTO_RFCOMM = 3;
    const uint BT_PORT_ANY = 0xFFFFFFFF;
    const uint FIONBIO = 0x8004667E;
    const int NS_BTH = 16;
    const int RNRSERVICE_REGISTER = 0, RNRSERVICE_DELETE = 2;

    [DllImport("ws2_32.dll", SetLastError = true)] static extern int WSAStartup(ushort w, IntPtr d);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int socket(int af, int type, int proto);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int bind(int s, byte[] name, int len);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int listen(int s, int backlog);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int getsockname(int s, byte[] name, ref int len);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int accept(int s, byte[] name, ref int len);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int connect(int s, byte[] name, int len);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int recv(int s, byte[] buf, int len, int flags);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int send(int s, byte[] buf, int len, int flags);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int ioctlsocket(int s, uint cmd, ref uint arg);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int closesocket(int s);
    [DllImport("ws2_32.dll", EntryPoint = "WSASetServiceW", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern int WSASetService(IntPtr qs, int op, int flags);
    [DllImport("ws2_32.dll")] static extern int WSAGetLastError();
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int select(int nfds, IntPtr rd, IntPtr wr, IntPtr ex, ref TimeVal tv);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int getsockopt(int s, int level, int optname, out int optval, ref int optlen);
    [StructLayout(LayoutKind.Sequential)] public struct TimeVal { public int tv_sec; public int tv_usec; }

    const int SLOTS = 2;
    static readonly int[] listeners = new int[SLOTS] { -1, -1 };
    static readonly int[] conns = new int[SLOTS] { -1, -1 };
    static readonly IntPtr[] pQs = new IntPtr[SLOTS];
    static readonly IntPtr[] pName = new IntPtr[SLOTS];
    static readonly IntPtr[] pGuid = new IntPtr[SLOTS];
    static readonly IntPtr[] pCs = new IntPtr[SLOTS];
    static readonly IntPtr[] pSa = new IntPtr[SLOTS];
    static bool wsaReady = false;

    static byte[] SockAddr(ushort af, ulong addr, Guid svc, uint port) {
        var b = new byte[30];
        BitConverter.GetBytes(af).CopyTo(b, 0);
        BitConverter.GetBytes(addr).CopyTo(b, 2);
        svc.ToByteArray().CopyTo(b, 10);
        BitConverter.GetBytes(port).CopyTo(b, 26);
        return b;
    }

    public static string Init() {
        if (IntPtr.Size != 8) return "ERR 仅支持 64 位 PowerShell";
        if (!wsaReady) {
            IntPtr wsa = Marshal.AllocHGlobal(512);
            for (int i = 0; i < 512; i++) Marshal.WriteByte(wsa, i, 0);
            int rc = WSAStartup(0x0202, wsa);
            Marshal.FreeHGlobal(wsa);
            if (rc != 0) return "ERR WSAStartup=" + rc;
            wsaReady = true;
        }
        return "OK";
    }

    static ulong ParseBtAddr(string mac) {
        var p = mac.Split(':');
        ulong v = 0;
        for (int i = 0; i < 6; i++) { v = (v << 8) | Convert.ToByte(p[i], 16); }
        return v;
    }

    /** 主动连手机的 RFCOMM 服务：[channel] > 0 时按通道号直连，否则按 [uuidStr] 查 SDP。 */
    public static string Connect(int slot, string mac, string uuidStr, int channel) {
        if (slot < 0 || slot >= SLOTS) return "ERR bad slot";
        if (Init() != "OK") return "ERR wsa";
        if (conns[slot] != -1) return "ERR already connected(" + slot + ")";
        int s = socket(AF_BTH, SOCK_STREAM, BTHPROTO_RFCOMM);
        if (s == -1) return "ERR socket=" + WSAGetLastError();
        Guid svc = Guid.Empty;
        if (!string.IsNullOrEmpty(uuidStr)) { svc = new Guid(uuidStr); }
        uint port = channel > 0 ? (uint)channel : BT_PORT_ANY;
        var sa = SockAddr(AF_BTH, ParseBtAddr(mac), svc, port);
        if (connect(s, sa, sa.Length) != 0) {
            int e = WSAGetLastError();
            closesocket(s);
            return "ERR connect=" + e;
        }
        uint mode = 1;
        ioctlsocket(s, FIONBIO, ref mode);
        conns[slot] = s;
        return "OK";
    }

    /** 按通道号扫描连接（非阻塞 connect + select 800ms/通道）：返回 OK:通道 或 ERR:错误码。 */
    public static string ConnectScan(int slot, string mac, int fromCh, int toCh) {
        if (slot < 0 || slot >= SLOTS) return "ERR bad-slot";
        if (Init() != "OK") return "ERR wsa";
        if (conns[slot] != -1) return "ERR already-connected";
        ulong addr = ParseBtAddr(mac);
        int lastErr = 0;
        for (int ch = fromCh; ch <= toCh; ch++) {
            int s = socket(AF_BTH, SOCK_STREAM, BTHPROTO_RFCOMM);
            if (s == -1) { lastErr = WSAGetLastError(); continue; }
            uint nb = 1;
            ioctlsocket(s, FIONBIO, ref nb);
            int rc = connect(s, SockAddr(AF_BTH, addr, Guid.Empty, (uint)ch), 30);
            if (rc != 0) {
                int e = WSAGetLastError();
                if (e != 10035) { lastErr = e; closesocket(s); continue; }
                // 非阻塞连接进行中：等 800ms 看是否可写
                var h = Marshal.AllocHGlobal(544);
                for (int i = 0; i < 544; i++) Marshal.WriteByte(h, i, 0);
                Marshal.WriteInt32(h, 0, 1);            // fd_count
                Marshal.WriteInt64(h, 8, (long)s);      // fd_array[0]（64 位 SOCKET，偏移 8）
                var tv = new TimeVal { tv_sec = 0, tv_usec = 800000 };
                int n = select(0, IntPtr.Zero, h, IntPtr.Zero, ref tv);
                int cnt = Marshal.ReadInt32(h);
                long fd0 = Marshal.ReadInt64(h, 8);
                int selErr = WSAGetLastError();
                Marshal.FreeHGlobal(h);
                if (n <= 0 || cnt <= 0 || fd0 != (long)s) { lastErr = (n < 0 ? selErr : 10060); closesocket(s); continue; }
                int soErr = 0, soLen = 4;
                getsockopt(s, 0xFFFF, 0x1007, out soErr, ref soLen);
                if (soErr != 0) { lastErr = soErr; closesocket(s); continue; }
            }
            conns[slot] = s;
            return "OK:" + ch;
        }
        return "ERR:" + lastErr;
    }
    public static string StartListen(int slot) {
        if (slot < 0 || slot >= SLOTS) return "ERR bad slot";
        if (Init() != "OK") return "ERR wsa";
        if (listeners[slot] != -1) return "ERR already listening(" + slot + ")";
        int s = socket(AF_BTH, SOCK_STREAM, BTHPROTO_RFCOMM);
        if (s == -1) return "ERR socket=" + WSAGetLastError();
        var sa = SockAddr(AF_BTH, 0, Guid.Empty, BT_PORT_ANY);
        if (bind(s, sa, sa.Length) != 0) { int e = WSAGetLastError(); closesocket(s); return "ERR bind=" + e; }
        if (listen(s, 4) != 0) { int e = WSAGetLastError(); closesocket(s); return "ERR listen=" + e; }
        int len = 30; var ob = new byte[30];
        if (getsockname(s, ob, ref len) != 0) { int e = WSAGetLastError(); closesocket(s); return "ERR getsockname=" + e; }
        uint ch = BitConverter.ToUInt32(ob, 26);
        uint mode = 1;
        ioctlsocket(s, FIONBIO, ref mode);
        listeners[slot] = s;
        ulong localAddr = BitConverter.ToUInt64(ob, 2);
        string mac = string.Format("{0:X2}:{1:X2}:{2:X2}:{3:X2}:{4:X2}:{5:X2}",
            (localAddr >> 40) & 0xFF, (localAddr >> 32) & 0xFF, (localAddr >> 24) & 0xFF,
            (localAddr >> 16) & 0xFF, (localAddr >> 8) & 0xFF, localAddr & 0xFF);
        return "channel=" + ch + ";addr=" + mac;
    }

    public static string PublishSdp(int slot, uint channel, string serviceName, string uuidStr) {
        if (slot < 0 || slot >= SLOTS) return "ERR bad slot";
        Guid svc = new Guid(uuidStr);
        byte[] sa = SockAddr(AF_BTH, 0, svc, channel);
        pSa[slot] = Marshal.AllocHGlobal(sa.Length);
        Marshal.Copy(sa, 0, pSa[slot], sa.Length);
        pCs[slot] = Marshal.AllocHGlobal(40);
        for (int i = 0; i < 40; i++) Marshal.WriteByte(pCs[slot], i, 0);
        Marshal.WriteIntPtr(pCs[slot], 0, pSa[slot]);
        Marshal.WriteInt32(pCs[slot], 8, sa.Length);
        Marshal.WriteInt32(pCs[slot], 32, SOCK_STREAM);
        Marshal.WriteInt32(pCs[slot], 36, BTHPROTO_RFCOMM);
        pName[slot] = Marshal.StringToHGlobalUni(serviceName);
        pGuid[slot] = Marshal.AllocHGlobal(16);
        Marshal.Copy(svc.ToByteArray(), 0, pGuid[slot], 16);
        pQs[slot] = Marshal.AllocHGlobal(128);
        for (int i = 0; i < 128; i++) Marshal.WriteByte(pQs[slot], i, 0);
        Marshal.WriteInt32(pQs[slot], 0, 120);
        Marshal.WriteIntPtr(pQs[slot], 8, pName[slot]);
        Marshal.WriteIntPtr(pQs[slot], 16, pGuid[slot]);
        Marshal.WriteInt32(pQs[slot], 40, NS_BTH);
        Marshal.WriteInt32(pQs[slot], 88, 1);
        Marshal.WriteIntPtr(pQs[slot], 96, pCs[slot]);
        Marshal.WriteIntPtr(pQs[slot], 112, IntPtr.Zero);
        int rc = WSASetService(pQs[slot], RNRSERVICE_REGISTER, 0);
        int err = WSAGetLastError();
        if (rc != 0) { FreeSdp(slot); return "ERR rc=" + rc + " err=" + err; }
        return "OK";
    }

    static void FreeSdp(int slot) {
        if (pQs[slot] != IntPtr.Zero) { Marshal.FreeHGlobal(pQs[slot]); pQs[slot] = IntPtr.Zero; }
        if (pName[slot] != IntPtr.Zero) { Marshal.FreeHGlobal(pName[slot]); pName[slot] = IntPtr.Zero; }
        if (pGuid[slot] != IntPtr.Zero) { Marshal.FreeHGlobal(pGuid[slot]); pGuid[slot] = IntPtr.Zero; }
        if (pCs[slot] != IntPtr.Zero) { Marshal.FreeHGlobal(pCs[slot]); pCs[slot] = IntPtr.Zero; }
        if (pSa[slot] != IntPtr.Zero) { Marshal.FreeHGlobal(pSa[slot]); pSa[slot] = IntPtr.Zero; }
    }

    public static string UnpublishSdp(int slot) {
        if (slot < 0 || slot >= SLOTS || pQs[slot] == IntPtr.Zero) return "SKIP";
        int rc = WSASetService(pQs[slot], RNRSERVICE_DELETE, 0);
        int err = WSAGetLastError();
        FreeSdp(slot);
        return "rc=" + rc + " err=" + err;
    }

    public static string PollAccept(int slot) {
        if (slot < 0 || slot >= SLOTS || listeners[slot] == -1) return "ERR no listener(" + slot + ")";
        if (conns[slot] != -1) return "";
        int len = 30; var ob = new byte[30];
        int c = accept(listeners[slot], ob, ref len);
        if (c == -1) {
            int e = WSAGetLastError();
            if (e == 10035) return "";
            return "ERR:accept=" + e;
        }
        uint mode = 1;
        ioctlsocket(c, FIONBIO, ref mode);
        conns[slot] = c;
        ulong addr = BitConverter.ToUInt64(ob, 2);
        string mac = string.Format("{0:X2}:{1:X2}:{2:X2}:{3:X2}:{4:X2}:{5:X2}",
            (addr >> 40) & 0xFF, (addr >> 32) & 0xFF, (addr >> 24) & 0xFF,
            (addr >> 16) & 0xFF, (addr >> 8) & 0xFF, addr & 0xFF);
        return "PEER=" + mac;
    }

    public static string PollRecv(int slot) {
        if (slot < 0 || slot >= SLOTS || conns[slot] == -1) return null;
        var buf = new byte[8192];
        int n = recv(conns[slot], buf, buf.Length, 0);
        if (n > 0) {
            var sb = new StringBuilder(n * 2);
            for (int i = 0; i < n; i++) sb.Append(buf[i].ToString("X2"));
            return "HEX:" + sb.ToString();
        }
        int err = WSAGetLastError();
        if (n == 0 || err == 10054 || err == 10053) { closesocket(conns[slot]); conns[slot] = -1; return "CLOSED"; }
        if (err == 10035) return null;
        closesocket(conns[slot]); conns[slot] = -1;
        return "ERR:recv=" + err;
    }

    public static string SendBytes(int slot, byte[] data) {
        if (slot < 0 || slot >= SLOTS || conns[slot] == -1) return "ERR not connected(" + slot + ")";
        int sent = 0, spins = 0;
        while (sent < data.Length) {
            byte[] slice = new byte[data.Length - sent];
            Array.Copy(data, sent, slice, 0, slice.Length);
            int n = send(conns[slot], slice, slice.Length, 0);
            if (n > 0) { sent += n; spins = 0; continue; }
            int err = WSAGetLastError();
            if (err == 10035 && spins < 200) { spins++; System.Threading.Thread.Sleep(5); continue; }
            return "ERR sent=" + sent + "/" + data.Length + " err=" + err;
        }
        return "OK";
    }

    public static void CloseConn(int slot) {
        if (slot >= 0 && slot < SLOTS && conns[slot] != -1) { closesocket(conns[slot]); conns[slot] = -1; }
    }

    public static void CloseListener(int slot) {
        if (slot >= 0 && slot < SLOTS && listeners[slot] != -1) { closesocket(listeners[slot]); listeners[slot] = -1; }
        try { UnpublishSdp(slot); } catch { }
    }

    public static void Shutdown(int slot) {
        CloseConn(slot);
        CloseListener(slot);
    }

    public static void ShutdownAll() {
        for (int i = 0; i < SLOTS; i++) Shutdown(i);
    }

    public static bool HasListener(int slot) { return slot >= 0 && slot < SLOTS && listeners[slot] != -1; }
    public static bool HasConn(int slot) { return slot >= 0 && slot < SLOTS && conns[slot] != -1; }
}
'@

if (-not ('BtNative' -as [type])) {
    Load-NativeType 'OpenHcBt' $script:NativeBtSource
}
