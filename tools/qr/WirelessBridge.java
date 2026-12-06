import io.github.gcbond.openhc.core.auth.LocalIdentity;
import io.github.gcbond.openhc.core.auth.ServiceId;
import io.github.gcbond.openhc.core.auth.TrustStore;
import io.github.gcbond.openhc.core.auth.TrustStoreCodec;
import io.github.gcbond.openhc.core.auth.TrustStoreSnapshot;
import io.github.gcbond.openhc.core.auth.TrustedPeer;
import io.github.gcbond.openhc.core.common.identity.IdentityAssets;
import io.github.gcbond.openhc.core.hisight.AccessUnit;
import io.github.gcbond.openhc.core.hisight.AccessUnitSink;
import io.github.gcbond.openhc.core.hisight.HiSightInput;
import io.github.gcbond.openhc.core.nearby.WifiMode;
import io.github.gcbond.openhc.core.session.DisplaySettings;
import io.github.gcbond.openhc.core.session.SocketRunner;
import io.github.gcbond.openhc.core.session.WirelessAction;
import io.github.gcbond.openhc.core.session.WirelessChannel;
import io.github.gcbond.openhc.core.session.WirelessEvent;
import io.github.gcbond.openhc.core.session.WirelessOutput;
import io.github.gcbond.openhc.core.session.WirelessReceiverConfig;
import io.github.gcbond.openhc.core.session.WirelessReceiverSession;
import io.github.gcbond.openhc.core.session.WirelessRunnerBridge;
import io.github.gcbond.openhc.core.session.WirelessTimeouts;
import io.github.gcbond.openhc.core.session.WifiNetwork;

import kotlin.Unit;
import kotlin.jvm.functions.Function0;
import kotlin.jvm.functions.Function1;

import java.io.BufferedReader;
import java.io.FileOutputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardCopyOption;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.List;
import java.util.TimeZone;
import java.util.concurrent.ConcurrentLinkedQueue;

/**
 * WirelessBridge: 用上游 WirelessReceiverSession + SocketRunner 跑完整无线编排。
 *
 * 架构：
 *   本进程（JVM）负责：nearby / 认证 / dmsdp / hisight 全部协议 + 所有 TCP（上游 SocketRunner 自己做）
 *   PowerShell 负责：经典蓝牙（Win32 RFCOMM 服务端/客户端、SDP）与"Wi-Fi 网络"信息
 *
 * 双向行协议（stdin 命令 / stdout 输出，每个命令以 DONE 结束）：
 *   PS -> JVM: START / PUMP / LISTENED / ACCEPTED / DATA / CLOSED / IOERR / NETWORK / STOP / QUIT
 *   JVM -> PS: PLAT=... （平台动作请求）/ EVENT=... （无线事件）/ VIDEO=... / DONE
 */
public final class WirelessBridge {

    /** 落盘信任库。 */
    static final class FileTrustStore implements TrustStore {
        private final Path file;
        private final List<LocalIdentity> identities;
        private final List<TrustedPeer> peers;

        FileTrustStore(Path file) throws Exception {
            this.file = file;
            TrustStoreSnapshot snap = new TrustStoreSnapshot(new ArrayList<>(), new ArrayList<>());
            if (file != null && Files.exists(file)) {
                snap = TrustStoreCodec.INSTANCE.decode(Files.readAllBytes(file));
            }
            this.identities = new ArrayList<>(snap.getIdentities());
            this.peers = new ArrayList<>(snap.getPeers());
        }

        private static boolean sameId(ServiceId a, byte[] aId, ServiceId b, byte[] bId) {
            return a.equals(b) && java.util.Arrays.equals(aId, bId);
        }

        @Override
        public synchronized LocalIdentity findLocalIdentity(ServiceId serviceId, byte[] authId) {
            for (LocalIdentity id : identities) {
                if (sameId(id.getServiceId(), id.getAuthId(), serviceId, authId)) return id;
            }
            return null;
        }

        @Override
        public synchronized TrustedPeer findPeer(ServiceId serviceId, byte[] authId) {
            for (TrustedPeer p : peers) {
                if (sameId(p.getServiceId(), p.getAuthId(), serviceId, authId)) return p;
            }
            return null;
        }

        @Override
        public synchronized void commitPairing(LocalIdentity identity, TrustedPeer peer) {
            identities.removeIf(id -> sameId(id.getServiceId(), id.getAuthId(), identity.getServiceId(), identity.getAuthId()));
            identities.add(identity);
            peers.removeIf(p -> sameId(p.getServiceId(), p.getAuthId(), peer.getServiceId(), peer.getAuthId()));
            peers.add(peer);
            if (file != null) {
                try {
                    Files.createDirectories(file.getParent());
                    Path tmp = file.resolveSibling(file.getFileName() + ".tmp");
                    Files.write(tmp, TrustStoreCodec.INSTANCE.encode(new TrustStoreSnapshot(identities, peers)));
                    try {
                        Files.move(tmp, file, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
                    } catch (Exception e) {
                        Files.move(tmp, file, StandardCopyOption.REPLACE_EXISTING);
                    }
                } catch (Exception e) {
                    throw new IllegalStateException("信任库写盘失败: " + e.getMessage(), e);
                }
            }
        }
    }

    private static final ConcurrentLinkedQueue<String> outbox = new ConcurrentLinkedQueue<>();
    private static WirelessReceiverSession session;
    private static WirelessRunnerBridge bridge;
    private static SocketRunner runner;
    private static OutputStream videoOut;
    private static long videoFrames = 0;
    private static ServerSocket videoServer;
    private static volatile OutputStream videoSocketOut;
    private static ServerSocket audioServer;
    private static volatile OutputStream audioSocketOut;
    private static OutputStream audioFile;
    private static long audioBytes = 0;

    public static void main(String[] args) throws Exception {
        if (args.length < 3) {
            System.err.println("usage: WirelessBridge <identity.json> <btAddr> <dataDir>");
            System.exit(2);
        }
        String json = new String(Files.readAllBytes(Paths.get(args[0])), StandardCharsets.UTF_8);
        IdentityAssets assets = IdentityAssets.Companion.parse(json);
        String bt = args[1];
        Path dataDir = Paths.get(args[2]);
        try { audioFile = new FileOutputStream(dataDir.resolve("audio.pcm").toFile()); } catch (Exception ignore) { }
        Path trustFile = dataDir.resolve("trust-store.bin");
        FileTrustStore trustStore;
        try {
            trustStore = new FileTrustStore(trustFile);
        } catch (Exception e) {
            enqueue("EVENT=TRUST_STORE_ERROR " + e.getMessage());
            trustStore = new FileTrustStore(null);
        }
        try {
            Files.createDirectories(dataDir);
            videoOut = new FileOutputStream(dataDir.resolve("video.h264").toFile());
        } catch (Exception e) {
            enqueue("EVENT=VIDEO_OPEN_ERROR " + e.getMessage());
            videoOut = null;
        }

        BufferedReader in = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));
        PrintStream out = new PrintStream(System.out, true, "UTF-8");

        String line;
        while ((line = in.readLine()) != null) {
            line = line.trim();
            if (!line.isEmpty() && (line.charAt(0) == '\uFEFF' || line.charAt(0) == '\u200B')) {
                line = line.substring(1).trim();
            }
            if (line.isEmpty()) continue;
            int sp = line.indexOf(' ');
            String cmd = (sp < 0 ? line : line.substring(0, sp))
                    .replace("\uFEFF", "").replace("\u200B", "").trim().toUpperCase();
            String rest = sp < 0 ? "" : line.substring(sp + 1).replace("\uFEFF", "").trim();
            try {
                switch (cmd) {
                    case "START_RECONNECT": {
                        String[] rr = rest.split("\\s+");
                        String phoneAddr = rr[0];
                        String phoneName = rr.length > 1 ? fromHexUtf8(rr[1]) : "phone";
                        DisplaySettings display = new DisplaySettings(1280, 720, 30, 160, 1.0, null, null);
                        WirelessReceiverConfig config = new WirelessReceiverConfig(
                                assets, bt, display, trustStore, false,
                                assets.getAuthEnvelopeVersion(),
                                new SecureRandom(),
                                (Function0<Long>) () -> System.currentTimeMillis(),
                                TimeZone.getDefault(),
                                null,
                                true, true, true,
                                new WirelessTimeouts(5_000L, 120_000L, 10_000L, 20_000L, 9_000L, 20_000L, 120_000L),
                                new io.github.gcbond.openhc.core.session.AudioSettings(
                                        io.github.gcbond.openhc.core.dmsdp.audio.AudioTransport.TCP,
                                        io.github.gcbond.openhc.core.dmsdp.audio.AudioCodec.PCM,
                                        true,
                                        java.util.Collections.<String>emptySet(),
                                        java.util.Collections.<String>emptySet()));
                        session = new WirelessReceiverSession(config, new VideoSink(),
                                new AudioSink());
                        bridge = new WirelessRunnerBridge(session,
                                (Function1<Long, List<WirelessOutput>>) t -> session.startReconnect(phoneAddr, phoneName, t),
                                (Function1<WirelessOutput, Unit>) o -> { handlePlatform(o); return Unit.INSTANCE; });
                        runner = new SocketRunner(bridge,
                                (Function1<io.github.gcbond.openhc.core.session.SessionEvent, Unit>) ev -> { enqueue("SESSION=" + ev); return Unit.INSTANCE; },
                                new SocketRunner.Options(3_000, 64 * 1024, 2, 4, 3_000L, "openhc-session", (Function1<String, Unit>) msg -> { enqueue("LOG=" + msg); return Unit.INSTANCE; }));
                        bridge.attach(runner);
                        runner.start();
                        enqueue("EVENT=RECONNECT_STARTED");
                        long dl = System.currentTimeMillis() + 3000;
                        while (System.currentTimeMillis() < dl && outbox.isEmpty()) Thread.sleep(20);
                        Thread.sleep(120);
                        break;
                    }
                    case "START": {
                        DisplaySettings display = new DisplaySettings(1280, 720, 30, 160, 1.0, null, null);
                        WirelessReceiverConfig config = new WirelessReceiverConfig(
                                assets, bt, display, trustStore, false,
                                assets.getAuthEnvelopeVersion(),
                                new SecureRandom(),
                                (Function0<Long>) () -> System.currentTimeMillis(),
                                TimeZone.getDefault(),
                                null,
                                true, true, true,
                                new WirelessTimeouts(5_000L, 120_000L, 10_000L, 20_000L, 9_000L, 20_000L, 120_000L),
                                new io.github.gcbond.openhc.core.session.AudioSettings(
                                        io.github.gcbond.openhc.core.dmsdp.audio.AudioTransport.TCP,
                                        io.github.gcbond.openhc.core.dmsdp.audio.AudioCodec.PCM,
                                        true,
                                        java.util.Collections.<String>emptySet(),
                                        java.util.Collections.<String>emptySet()));
                        session = new WirelessReceiverSession(config, new VideoSink(),
                                new AudioSink());
                        bridge = new WirelessRunnerBridge(session,
                                (Function1<Long, List<WirelessOutput>>) t -> session.start(t),
                                (Function1<WirelessOutput, Unit>) o -> {
                                    handlePlatform(o);
                                    return Unit.INSTANCE;
                                });
                        runner = new SocketRunner(bridge,
                                (Function1<io.github.gcbond.openhc.core.session.SessionEvent, Unit>) ev -> {
                                    enqueue("SESSION=" + ev);
                                    return Unit.INSTANCE;
                                },
                                new SocketRunner.Options(3_000, 64 * 1024, 2, 4, 3_000L, "openhc-session", (Function1<String, Unit>) msg -> { enqueue("LOG=" + msg); return Unit.INSTANCE; }));
                        bridge.attach(runner);
                        runner.start();
                        enqueue("EVENT=BRIDGE_STARTED");
                        // 等协议线程跑完 start()，把首批平台动作/事件排出来
                        long deadline = System.currentTimeMillis() + 3000;
                        while (System.currentTimeMillis() < deadline && outbox.isEmpty()) {
                            Thread.sleep(20);
                        }
                        Thread.sleep(150);
                        break;
                    }
                    case "PUMP": {
                        break; // 输出在下面统一排出
                    }
                    case "LISTENED": {
                        String[] p = rest.split("\\s+");
                        int id = Integer.parseInt(p[0]);
                        int channel = Integer.parseInt(p[1]);
                        submit(t -> bridge.onListening(id, channel, t));
                        break;
                    }
                    case "ACCEPTED": {
                        String[] p = rest.split("\\s+");
                        int id = Integer.parseInt(p[0]);
                        String remote = p.length > 1 ? p[1] : "0.0.0.0";
                        submit(t -> bridge.onAccepted(id, remote, t));
                        break;
                    }
                    case "DATA": {
                        String[] p = rest.split("\\s+");
                        int id = Integer.parseInt(p[0]);
                        byte[] data = parseHex(p.length > 1 ? p[1] : "");
                        submit(t -> bridge.onData(id, data, 0, data.length, t));
                        break;
                    }
                    case "CONNECTED": {
                        int id = Integer.parseInt(rest.trim());
                        submit(t -> bridge.onConnected(id, t));
                        break;
                    }
                    case "CLOSED": {
                        int id = Integer.parseInt(rest.trim());
                        submit(t -> bridge.onClosed(id, t));
                        break;
                    }
                    case "IOERR": {
                        String[] p = rest.split("\\s+", 2);
                        int id = Integer.parseInt(p[0]);
                        String msg = p.length > 1 ? p[1] : "io error";
                        submit(t -> bridge.onIoError(id, msg, t));
                        break;
                    }
                    case "NETWORK": {
                        // NETWORK <id> <localIp> <ssidHex> <bssidHex> <passHex> <freq>
                        String[] p = rest.split("\\s+");
                        int id = Integer.parseInt(p[0]);
                        WifiNetwork net = new WifiNetwork(p[1], fromHexUtf8(p[2]), fromHexUtf8(p[3]),
                                fromHexUtf8(p[4]), Integer.parseInt(p[5]), WifiMode.HOTSPOT);
                        submit(t -> bridge.onWifiNetworkReady(id, net, t));
                        break;
                    }
                    case "VIDEO_PORT": {
                        int port = Integer.parseInt(rest.trim());
                        if (videoServer != null) { try { videoServer.close(); } catch (Exception ignore) { } }
                        int actualVp = -1;
                        for (int attempt = 0; attempt < 20; attempt++) {
                            int tryPort = attempt == 0 ? port : 20000 + (int) (Math.random() * 20000);
                            try {
                                ServerSocket cand = new ServerSocket();
                                cand.setReuseAddress(true);
                                cand.bind(new InetSocketAddress("127.0.0.1", tryPort));
                                videoServer = cand;
                                actualVp = tryPort;
                                break;
                            } catch (Exception ignore) { }
                        }
                        if (actualVp < 0) { out.println("ERR=VIDEO_PORT_BIND_FAILED"); break; }
                        final ServerSocket srv = videoServer;
                        Thread th = new Thread(() -> {
                            while (!srv.isClosed()) {
                                try {
                                    Socket s = srv.accept();
                                    s.setTcpNoDelay(true);
                                    videoSocketOut = s.getOutputStream();
                                    enqueue("EVENT=VIDEO_CLIENT_CONNECTED");
                                } catch (Exception e) {
                                    break;
                                }
                            }
                        }, "video-accept");
                        th.setDaemon(true);
                        th.start();
                        out.println("VIDEO_LISTEN=" + actualVp);
                        break;
                    }
                    case "AUDIO_PORT": {
                        int ap = Integer.parseInt(rest.trim());
                        Thread th = new Thread(() -> {
                            int tries = 0;
                            while (tries < 200) {
                                try {
                                    Socket s = new Socket();
                                    s.connect(new InetSocketAddress("127.0.0.1", ap), 1000);
                                    s.setTcpNoDelay(true);
                                    audioSocketOut = s.getOutputStream();
                                    enqueue("EVENT=AUDIO_CLIENT_CONNECTED");
                                    return;
                                } catch (Exception e) {
                                    tries++;
                                    try { Thread.sleep(300); } catch (InterruptedException ignore) { }
                                }
                            }
                            enqueue("EVENT=AUDIO_CONNECT_FAILED");
                        }, "audio-connect");
                        th.setDaemon(true);
                        th.start();
                        out.println("AUDIO_CONNECT=" + ap);
                        break;
                    }                    case "TOUCH": {
                        // TOUCH <DOWN|MOVE|UP> <x> <y> [width height]
                        String[] p = rest.split("\\s+");
                        HiSightInput.Touch.Action act = HiSightInput.Touch.Action.valueOf(p[0].toUpperCase());
                        int x = Integer.parseInt(p[1]);
                        int y = Integer.parseInt(p[2]);
                        int w = p.length > 3 ? Integer.parseInt(p[3]) : 1280;
                        int h = p.length > 4 ? Integer.parseInt(p[4]) : 720;
                        java.util.List<HiSightInput.Point> pts = new ArrayList<>();
                        pts.add(new HiSightInput.Point(0, Math.max(0, Math.min(w - 1, x)), Math.max(0, Math.min(h - 1, y))));
                        HiSightInput.Touch touch = new HiSightInput.Touch(act, pts, w, h);
                        submit(tm -> { try { return bridge.sendInput(touch); } catch (Exception e) { enqueue("ERR=TOUCH " + e.getMessage()); return new ArrayList<>(); } });
                        break;
                    }
                    case "KEY": {
                        // KEY <DOWN|UP> <androidKeyCode> [metaState]
                        String[] p = rest.split("\\s+");
                        HiSightInput.Key.Action act = HiSightInput.Key.Action.valueOf(p[0].toUpperCase());
                        int code = Integer.parseInt(p[1]);
                        long meta = p.length > 2 ? Long.parseLong(p[2]) : 0L;
                        HiSightInput.Key key = new HiSightInput.Key(act, code, meta);
                        submit(tm -> { try { return bridge.sendInput(key); } catch (Exception e) { enqueue("ERR=KEY " + e.getMessage()); return new ArrayList<>(); } });
                        break;
                    }
                    case "TEXT": {
                        byte[] raw = parseHex(rest.trim());
                        String text = new String(raw, StandardCharsets.UTF_8);
                        HiSightInput.Text txt = new HiSightInput.Text(text);
                        submit(tm -> { try { return bridge.sendInput(txt); } catch (Exception e) { enqueue("ERR=TEXT 手机未协商成文输入: " + e.getMessage()); return new ArrayList<>(); } });
                        break;
                    }
                    case "STOP": {
                        if (runner != null) { try { runner.close(); } catch (Exception ignore) { } }
                        enqueue("EVENT=BRIDGE_STOPPED");
                        break;
                    }
                    case "QUIT": {
                        if (runner != null) { try { runner.close(); } catch (Exception ignore) { } }
                        out.println("BYE");
                        out.println("DONE");
                        return;
                    }
                    default: {
                        enqueue("ERR=unknown command " + cmd);
                    }
                }
            } catch (Exception e) {
                enqueue("ERR=" + e.getClass().getSimpleName() + ":" + brief(e.getMessage()));
            }
            String o;
            while ((o = outbox.poll()) != null) out.println(o);
            out.println("DONE");
        }
    }

    /** 平台动作 / 无线事件 -> 输出行。在协议线程上调用，只做入队。 */
    private static void handlePlatform(WirelessOutput output) {
        if (output instanceof WirelessAction) {
            WirelessAction a = (WirelessAction) output;
            if (a instanceof WirelessAction.ListenRfcomm) {
                WirelessAction.ListenRfcomm l = (WirelessAction.ListenRfcomm) a;
                enqueue("PLAT=LISTEN_RFCOMM " + l.getId() + " " + l.getChannel().name() + " "
                        + l.getUuid() + " " + l.getAcceptId() + " " + (l.getNeedChannelNumber() ? 1 : 0));
            } else if (a instanceof WirelessAction.ConnectRfcomm) {
                WirelessAction.ConnectRfcomm c = (WirelessAction.ConnectRfcomm) a;
                enqueue("PLAT=CONNECT_RFCOMM " + c.getId() + " " + c.getChannel().name() + " "
                        + c.getUuid() + " " + (c.getRfcommChannel() == null ? "-" : c.getRfcommChannel()));
            } else if (a instanceof WirelessAction.RfcommWrite) {
                WirelessAction.RfcommWrite w = (WirelessAction.RfcommWrite) a;
                enqueue("PLAT=RFCOMM_WRITE " + w.getId() + " " + toHex(w.getBytes()));
            } else if (a instanceof WirelessAction.RfcommClose) {
                enqueue("PLAT=RFCOMM_CLOSE " + a.getId());
            } else if (a instanceof WirelessAction.StartWifiNetwork) {
                enqueue("PLAT=START_WIFI " + a.getId());
            } else if (a instanceof WirelessAction.StopWifiNetwork) {
                enqueue("PLAT=STOP_WIFI " + a.getId());
            } else {
                enqueue("PLAT=UNKNOWN " + a);
            }
            return;
        }
        if (output instanceof WirelessEvent) {
            WirelessEvent e = (WirelessEvent) output;
            if (e instanceof WirelessEvent.PairingReady) {
                WirelessEvent.PairingReady pr = (WirelessEvent.PairingReady) e;
                enqueue("EVENT=PAIRING_READY " + toHex(pr.getQrCode().getBytes(StandardCharsets.UTF_8)) + " " + pr.getPinCode());
            } else if (e instanceof WirelessEvent.Ended) {
                enqueue("EVENT=ENDED " + ((WirelessEvent.Ended) e).getReason());
            } else {
                enqueue("EVENT=" + e);
            }
            return;
        }
        if (output instanceof WirelessOutput.Common) {
            // TCP 动作由 SocketRunner 执行，正常不会到平台回调
            return;
        }
    }

    /** AudioStreamListener：把手机音频原始字节写到 data/audio.pcm 与 TCP（若已连）。 */
    private static boolean audioFormatSent = false;
    private static boolean audioAacWarned = false;

    static final class AudioSink implements io.github.gcbond.openhc.core.dmsdp.audio.AudioStreamListener {
        @Override
        public void onAudioPacket(io.github.gcbond.openhc.core.dmsdp.audio.AudioPacket packet) {
            if (packet == null) return;
            try {
                if (!packet.getPlayable()) return;
                int off = packet.getOffset();
                int len = packet.getLength();
                if (len <= 0) return;
                io.github.gcbond.openhc.core.dmsdp.audio.AudioStreamInfo st = packet.getStream();
                if (!audioFormatSent && st != null) {
                    audioFormatSent = true;
                    enqueue("AUDIO_FORMAT=" + st.getSampleRate() + "," + st.getChannels() + "," + st.getBitsPerSample());
                }
                if (packet.getCodec() != io.github.gcbond.openhc.core.dmsdp.audio.AudioCodec.PCM) {
                    if (!audioAacWarned) { audioAacWarned = true; enqueue("EVENT=AUDIO_AAC_UNSUPPORTED"); }
                    return;
                }
                audioBytes += len;
                if (audioFile != null) { audioFile.write(packet.getData(), off, len); }
                OutputStream so = audioSocketOut;
                if (so != null) { try { so.write(packet.getData(), off, len); so.flush(); } catch (Exception ignore) { audioSocketOut = null; } }
                if (audioBytes % 200000 < len) enqueue("AUDIO_BYTES=" + audioBytes);
            } catch (Exception ignore) { }
        }

        @Override
        public void onAudioRawData(io.github.gcbond.openhc.core.dmsdp.audio.AudioStreamInfo stream, byte[] data, int offset, int length) { }

        @Override
        public void onAudioEvent(io.github.gcbond.openhc.core.dmsdp.audio.AudioEvent event) { enqueue("AUDIO_EVENT=" + event); }
    }
    /** AccessUnitSink：把 H.264 帧写到 data/video.h264。 */
    static final class VideoSink implements AccessUnitSink {
        @Override
        public void onAccessUnit(AccessUnit unit) {
            if (videoOut == null) return;
            try {
                int off = unit.getOffset();
                int len = unit.getLength();
                videoOut.write(unit.getData(), off, len);
                OutputStream so = videoSocketOut;
                if (so != null) {
                    try {
                        so.write(unit.getData(), off, len);
                        so.flush();
                    } catch (Exception ignore) {
                        videoSocketOut = null;
                    }
                }
                videoFrames++;
                if (videoFrames % 30 == 1) enqueue("VIDEO=" + videoFrames);
            } catch (Exception e) {
                enqueue("EVENT=VIDEO_WRITE_ERROR " + e.getMessage());
            }
        }
    }

    private static void submit(Function1<Long, List<io.github.gcbond.openhc.core.session.SessionOutput>> task) {
        if (runner == null) {
            enqueue("ERR=bridge not started");
            return;
        }
        runner.submit(task);
    }

    private static void enqueue(String line) {
        outbox.add(line);
    }

    private static String brief(String s) {
        if (s == null) return "";
        String t = s.replace('\n', ' ').replace('\r', ' ');
        return t.length() > 200 ? t.substring(0, 200) : t;
    }

    private static String fromHexUtf8(String hex) {
        return new String(parseHex(hex), StandardCharsets.UTF_8);
    }

    private static byte[] parseHex(String s) {
        String t = s.replace(" ", "").replace("\t", "");
        if (t.isEmpty()) return new byte[0];
        if ((t.length() & 1) != 0) throw new IllegalArgumentException("odd hex length " + t.length());
        byte[] out = new byte[t.length() / 2];
        for (int i = 0; i < out.length; i++) {
            out[i] = (byte) Integer.parseInt(t.substring(i * 2, i * 2 + 2), 16);
        }
        return out;
    }

    private static String toHex(byte[] data) {
        StringBuilder sb = new StringBuilder(data.length * 2);
        for (byte b : data) sb.append(String.format("%02X", b & 0xFF));
        return sb.toString();
    }
}
