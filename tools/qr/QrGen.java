import com.google.zxing.BarcodeFormat;
import com.google.zxing.EncodeHintType;
import com.google.zxing.common.BitMatrix;
import com.google.zxing.qrcode.QRCodeWriter;
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel;

import javax.imageio.ImageIO;
import java.awt.image.BufferedImage;
import java.io.File;
import java.util.HashMap;
import java.util.Map;

public final class QrGen {
    public static void main(String[] args) throws Exception {
        if (args.length < 2) {
            System.err.println("usage: QrGen <payload> <out.png> [scale]");
            System.exit(2);
        }
        String payload = args[0];
        String outPath = args[1];
        int scale = args.length > 2 ? Integer.parseInt(args[2]) : 8;

        Map<EncodeHintType, Object> hints = new HashMap<>();
        hints.put(EncodeHintType.CHARACTER_SET, "UTF-8");
        hints.put(EncodeHintType.ERROR_CORRECTION, ErrorCorrectionLevel.M);
        hints.put(EncodeHintType.MARGIN, 2);

        QRCodeWriter writer = new QRCodeWriter();
        BitMatrix matrix = writer.encode(payload, BarcodeFormat.QR_CODE, 0, 0, hints);
        int w = matrix.getWidth();
        int h = matrix.getHeight();

        BufferedImage img = new BufferedImage(w * scale, h * scale, BufferedImage.TYPE_INT_RGB);
        for (int y = 0; y < h * scale; y++) {
            for (int x = 0; x < w * scale; x++) {
                boolean black = matrix.get(x / scale, y / scale);
                img.setRGB(x, y, black ? 0x000000 : 0xFFFFFF);
            }
        }
        ImageIO.write(img, "png", new File(outPath));
        System.out.println("QR OK " + w + "x" + h + " scale=" + scale + " payloadLen=" + payload.length());
    }
}