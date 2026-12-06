# Sdp.ps1 - 原始 SDP 查询：用 L2CAP(PSM=1) 直接问蓝牙对方「某 UUID 的 RFCOMM 通道号」
# Windows 高层 SDP API（WSALookupServiceBegin）在本机不可用(10022)，这里自己实现最小的 SDP 客户端。
# 用法:
#   . tools\Sdp.ps1
#   Get-RfcommChannel -Address AA:BB:CC:DD:EE:01 -Uuid16 0xFE35

$script:SdpSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class SdpClientNative
{
    const int AF_BTH = 32, SOCK_STREAM = 1, BTHPROTO_L2CAP = 0x0100;
    const int SDP_PSM = 1;

    [DllImport("ws2_32.dll", SetLastError = true)] static extern int WSAStartup(ushort w, IntPtr d);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int socket(int af, int type, int proto);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int connect(int s, byte[] name, int len);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int send(int s, byte[] buf, int len, int flags);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int recv(int s, byte[] buf, int len, int flags);
    [DllImport("ws2_32.dll", SetLastError = true)] static extern int closesocket(int s);
    [DllImport("ws2_32.dll")] static extern int WSAGetLastError();

    static bool wsa = false;
    static void Init() { if (!wsa) { IntPtr m = Marshal.AllocHGlobal(512); for (int i = 0; i < 512; i++) Marshal.WriteByte(m, i, 0); WSAStartup(0x0202, m); Marshal.FreeHGlobal(m); wsa = true; } }

    static byte[] SockAddr(ulong addr, uint port)
    {
        var b = new byte[30];
        BitConverter.GetBytes((ushort)AF_BTH).CopyTo(b, 0);
        BitConverter.GetBytes(addr).CopyTo(b, 2); // BTH_ADDR（数值形式，与 MAC 十六进制等价）
        BitConverter.GetBytes(port).CopyTo(b, 26);
        return b;
    }

    static ulong ParseMac(string mac)
    {
        var p = mac.Replace("-", ":").Split(':');
        ulong v = 0;
        for (int i = 0; i < 6; i++) v = (v << 8) | Convert.ToByte(p[i], 16);
        return v;
    }

    /** 构造 ServiceSearchAttributeRequest（测试与调试用）。 */
    public static byte[] BuildRequest(int uuid16) {
        var p = new List<byte>();
        p.Add(0x06); p.Add(0x00); p.Add(0x01);
        var body = new List<byte>();
        body.Add(0x35); body.Add(0x03); body.Add(0x19);
        body.Add((byte)(uuid16 >> 8)); body.Add((byte)(uuid16 & 0xFF));
        body.Add(0xFF); body.Add(0xFF);
        body.Add(0x35); body.Add(0x05); body.Add(0x0A); body.Add(0x00); body.Add(0x04); body.Add(0x00); body.Add(0x04);
        body.Add(0x00);
        int plen = body.Count;
        p.Add((byte)(plen >> 8)); p.Add((byte)(plen & 0xFF));
        p.AddRange(body);
        return p.ToArray();
    }

    /** 解析 ServiceSearchAttributeResponse（测试与调试用）：返回通道号字符串或 ERR。 */
    public static string ParseResponse(byte[] buf, int got) {
        if (got < 5) return "ERR short";
        if (buf[0] != 0x07) return "ERR pdu=" + buf[0];
        int pos = 5;
        if (pos + 2 > got) return "ERR short";
        pos += 2; // 跳过 total attribute byte count (u16)
        if (pos >= got || buf[pos] != 0x35) return "ERR noattr";
        pos++;
        int dlen = 0;
        ReadLen(buf, ref pos, got, out dlen);
        int end = pos + dlen;
        if (end > got) end = got;
        while (pos + 3 <= end)
        {
            int attrId = (buf[pos] << 8) | buf[pos + 1]; pos += 2;
            if (pos >= end) break;
            pos++; // value 类型字节
            int vlen = 0;
            ReadLen(buf, ref pos, end, out vlen);
            int vend = pos + vlen;
            if (attrId == 0x0004)
            {
                int ch;
                if (TryParseProtocolList(buf, pos, vend, out ch)) return ch.ToString();
                return "ERR parse";
            }
            pos = vend;
        }
        return "ERR notfound";
    }

    public static string QueryRfcommChannel(string mac, int uuid16)
    {
        Init();
        int s = socket(AF_BTH, SOCK_STREAM, BTHPROTO_L2CAP);
        if (s == -1) return "ERR socket=" + WSAGetLastError();
        try
        {
            var sa = SockAddr(ParseMac(mac), SDP_PSM);
            if (connect(s, sa, sa.Length) != 0) return "ERR connect=" + WSAGetLastError();

            // ServiceSearchAttributeRequest (PDU 0x06)
            var p = new List<byte>();
            p.Add(0x06);                 // PDU ID
            p.Add(0x00); p.Add(0x01);    // transaction id
            var body = new List<byte>();
            // ServiceSearchPattern: DES([UUID16])
            body.Add(0x35); body.Add(0x03); body.Add(0x19);
            body.Add((byte)(uuid16 >> 8)); body.Add((byte)(uuid16 & 0xFF));
            // MaximumAttributeByteCount
            body.Add(0xFF); body.Add(0xFF);
            // AttributeIDList: DES([AttributeIDRange 0x0004..0x0004]) —— 只要 ProtocolDescriptorList
            body.Add(0x35); body.Add(0x05); body.Add(0x0A); body.Add(0x00); body.Add(0x04); body.Add(0x00); body.Add(0x04);
            // ContinuationState: 空
            body.Add(0x00);
            int plen = body.Count;
            p.Add((byte)(plen >> 8)); p.Add((byte)(plen & 0xFF));
            p.AddRange(body);
            byte[] req = p.ToArray();
            if (send(s, req, req.Length, 0) != req.Length) return "ERR send=" + WSAGetLastError();

            // 读响应，直到拿全一个 PDU
            var buf = new byte[8192];
            int got = 0;
            int total = -1;
            while (true)
            {
                int n = recv(s, buf, buf.Length - got, 0);
                if (n <= 0) return "ERR recv=" + WSAGetLastError();
                got += n;
                if (total < 0 && got >= 5)
                {
                    int pl = (buf[3] << 8) | buf[4];
                    total = 5 + pl;
                }
                if (total > 0 && got >= total) break;
                if (got >= buf.Length) break;
            }
            return ParseResponse(buf, got);

        }
        catch (Exception e) { return "ERR " + e.GetType().Name + ":" + e.Message; }
        finally { closesocket(s); }
    }

    /** 调试用：返回解析步骤，便于定位结构问题。 */
    public static string DebugParse(byte[] buf, int got) {
        var sb = new StringBuilder();
        if (got < 7) return "short";
        int pos = 5;
        sb.Append("totalCount=" + ((buf[5] << 8) | buf[6]) + " ");
        pos = 7;
        if (buf[pos] != 0x35) return sb.ToString() + " noattrList";
        pos++;
        int dlen = 0; int nb = ReadLen(buf, ref pos, got, out dlen);
        sb.Append("attrListLen=" + dlen + " pos=" + pos + " ");
        int end = pos + dlen; if (end > got) end = got;
        while (pos + 3 <= end) {
            int attrId = (buf[pos] << 8) | buf[pos + 1]; pos += 2;
            byte type = buf[pos]; pos++;
            int vlen = 0; ReadLen(buf, ref pos, end, out vlen);
            sb.Append("attr=0x" + attrId.ToString("X4") + " type=0x" + type.ToString("X2") + " vlen=" + vlen + " pos=" + pos + " ");
            int vend = pos + vlen;
            if (attrId == 0x0004) {
                int ch;
                bool ok = TryParseProtocolList(buf, pos, vend, out ch);
                return sb.ToString() + " protoOk=" + ok + " ch=" + ch;
            }
            pos = vend;
        }
        return sb.ToString() + " end";
    }

    static int ReadLen(byte[] buf, ref int pos, int got, out int len)
    {
        byte b = buf[pos]; pos++;
        if ((b & 0x80) == 0) { len = b; return 1; }
        int cnt = b & 0x7F;
        len = 0;
        for (int i = 0; i < cnt && pos < got; i++) { len = (len << 8) | buf[pos]; pos++; }
        return 1 + cnt;
    }

    // ProtocolDescriptorList: DES( DES(UUID16 L2CAP, u16 psm), DES(UUID16 RFCOMM, u8 channel) )
    static bool TryParseProtocolList(byte[] buf, int pos, int end, out int channel)
    {
        channel = 0;
        try
        {
            // 传入的 pos..end 已经是 DES 的内容（外层 35+len 已被 ParseResponse 消费），直接遍历元素
            while (pos < end)
            {
                if (buf[pos] != 0x35) break;
                pos++;
                int il = 0;
                ReadLen(buf, ref pos, end, out il);
                int iend = pos + il;
                // UUID16
                if (pos + 2 < iend && buf[pos] == 0x19)
                {
                    int uuid = (buf[pos + 1] << 8) | buf[pos + 2];
                    pos += 3;
                    if (uuid == 0x0003) // RFCOMM
                    {
                        if (buf[pos] == 0x08) { channel = buf[pos + 1]; return true; }
                    }
                }
                pos = iend;
            }
        }
        catch { }
        return false;
    }
}
'@

if (-not ('SdpClientNative' -as [type])) {
    if (Get-Command Load-NativeType -ErrorAction SilentlyContinue) {
        Load-NativeType 'OpenHcSdp' $script:SdpSource
    } else {
        Add-Type -TypeDefinition $script:SdpSource -ErrorAction Stop
    }
}

function Get-RfcommChannel {
    param([string]$Address, [int]$Uuid16 = 0xFE35)
    $r = [SdpClientNative]::QueryRfcommChannel($Address, $Uuid16)
    return $r
}
