package com.aydworks.obdeep;

import java.io.IOException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.BitSet;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

final class Obd {
    static final class NoData extends IOException {
        NoData() { super("NO DATA"); }
    }

    static List<byte[]> payloads(String reply, String request, int... prefix) throws IOException {
        String[] rows = reply.toUpperCase(Locale.ROOT).replace("SEARCHING...", "").replace(">", "").split("[\r\n]+");
        List<byte[]> values = new ArrayList<>();
        byte[] frame = null;
        int offset = 0;
        int index = 0;
        for (String row : rows) {
            String line = row.replaceAll("\\s+", "");
            if (line.isEmpty() || line.equals(request)) continue;
            // K-line (ISO 9141 / KWP) adapters print "BUS INIT: ...OK" before the first reply.
            if (line.matches("BUSINIT:\\.*OK")) continue;
            if (line.equals("NODATA")) {
                if (values.isEmpty() && frame == null) throw new NoData();
                throw new IOException("Mixed response");
            }
            String[] parts = line.split(":", -1);
            if (parts.length == 2) {
                if (frame == null || !parts[0].equals(Integer.toHexString(index & 15).toUpperCase(Locale.ROOT))) {
                    throw new IOException("Invalid frame index");
                }
                byte[] bytes = parse(parts[1]);
                int length = Math.min(bytes.length, frame.length - offset);
                System.arraycopy(bytes, 0, frame, offset, length);
                offset += length;
                index++;
                if (offset == frame.length) {
                    values.add(withoutPrefix(frame, prefix));
                    frame = null;
                }
            } else if (frame != null || parts.length != 1) {
                throw new IOException("Incomplete frame");
            } else if (line.matches("[0-9A-F]{3}")) {
                int length = Integer.parseInt(line, 16);
                if (length < prefix.length || length > 4095) throw new IOException("Invalid frame length");
                frame = new byte[length];
                offset = 0;
                index = 0;
            } else {
                values.add(withoutPrefix(parse(line), prefix));
            }
        }
        if (values.isEmpty() || frame != null) throw new IOException("Missing ECU payload");
        return values;
    }

    private static byte[] withoutPrefix(byte[] payload, int[] prefix) throws IOException {
        if (payload.length < prefix.length) throw new IOException("Unexpected ECU response");
        for (int i = 0; i < prefix.length; i++) {
            if ((payload[i] & 255) != prefix[i]) throw new IOException("Unexpected ECU response");
        }
        return Arrays.copyOfRange(payload, prefix.length, payload.length);
    }

    static byte[] parse(String value) throws IOException {
        if (!value.matches("(?:[0-9A-F]{2})+")) throw new IOException("Invalid hexadecimal value");
        byte[] bytes = new byte[value.length() / 2];
        for (int i = 0; i < bytes.length; i++) bytes[i] = (byte) Integer.parseInt(value.substring(i * 2, i * 2 + 2), 16);
        return bytes;
    }

    /** Twin of ELM.fuelKind: mode 01 PID 51 fuel type as "diesel" / "petrol", or null (no answer, electric, unknown). */
    static String fuelKind(int code) {
        switch (code) {
            case 4: case 19: case 23: return "diesel";
            case 1: case 2: case 3: case 5: case 6: case 7: case 9: case 10: case 11: case 12: case 13: case 14:
            case 16: case 17: case 18: case 21: case 22: return "petrol";
            default: return null;
        }
    }

    static BitSet supported(List<byte[]> rows, int base) throws IOException {
        BitSet pids = new BitSet();
        for (byte[] mask : rows) {
            if (mask.length != 4) throw new IOException("Invalid PID mask");
            for (int i = 0; i < 32; i++) if ((mask[i / 8] & (128 >> (i % 8))) != 0) pids.set(base + i + 1);
        }
        return pids;
    }

    static Set<String> codes(byte[] payload, boolean can) throws IOException {
        int start = can ? 1 : 0;
        if (payload.length < start) throw new IOException("Missing DTC count");
        int end = can ? start + (payload[0] & 255) * 2 : payload.length;
        if (end > payload.length || ((end - start) & 1) != 0) throw new IOException("Incomplete DTC");
        for (int i = end; i < payload.length; i++) if (payload[i] != 0) throw new IOException("Invalid DTC padding");
        Set<String> codes = new LinkedHashSet<>();
        for (int i = start; i < end; i += 2) {
            int a = payload[i] & 255;
            int b = payload[i + 1] & 255;
            if (a != 0 || b != 0) {
                codes.add(String.format(Locale.ROOT, "%c%d%X%02X", "PCBU".charAt(a >> 6), (a >> 4) & 3, a & 15, b));
            }
        }
        return codes;
    }

    record Sensor(int id, String tr, String en, String unit, int count) {
        String command() { return String.format(Locale.ROOT, "01%02X", id); }

        double read(byte[] bytes) throws IOException {
            if (bytes.length != count) throw new IOException("Invalid PID length");
            int a = bytes[0] & 255;
            int wide = count == 2 ? a * 256 + (bytes[1] & 255) : a;
            return switch (id) {
                case 0x0C -> wide / 4.0;
                case 0x04, 0x11, 0x2F -> a * 100.0 / 255;
                case 0x05, 0x0F, 0x46, 0x5C -> a - 40;
                case 0x10 -> wide / 100.0;
                case 0x42 -> wide / 1_000.0;
                case 0x0A -> a * 3;
                case 0x06, 0x07 -> (a - 128) * 100.0 / 128;
                case 0x5E -> wide / 20.0;
                case 0x14 -> a / 200.0;
                default -> wide;
            };
        }
    }

    static final List<Sensor> SENSORS = java.util.Arrays.asList(
        new Sensor(0x0D, "Hız", "Speed", "km/h", 1), new Sensor(0x0C, "Motor devri", "Engine speed", "rpm", 2),
        new Sensor(0x05, "Soğutma suyu", "Coolant", "°C", 1), new Sensor(0x04, "Motor yükü", "Engine load", "%", 1),
        new Sensor(0x11, "Gaz kelebeği", "Throttle", "%", 1), new Sensor(0x0F, "Emme havası", "Intake air", "°C", 1),
        new Sensor(0x0B, "Manifold basıncı", "Manifold pressure", "kPa", 1), new Sensor(0x10, "Hava akışı", "Mass airflow", "g/s", 2),
        new Sensor(0x2F, "Yakıt seviyesi", "Fuel level", "%", 1), new Sensor(0x1F, "Çalışma süresi", "Run time", "s", 2),
        new Sensor(0x42, "ECU voltajı", "ECU voltage", "V", 2), new Sensor(0x33, "Atmosfer basıncı", "Barometric pressure", "kPa", 1),
        new Sensor(0x46, "Ortam sıcaklığı", "Ambient temperature", "°C", 1), new Sensor(0x5C, "Motor yağı", "Engine oil", "°C", 1),
        new Sensor(0x0A, "Yakıt basıncı", "Fuel pressure", "kPa", 1), new Sensor(0x06, "Kısa dönem yakıt düzeltmesi", "Short-term fuel trim", "%", 1),
        new Sensor(0x07, "Uzun dönem yakıt düzeltmesi", "Long-term fuel trim", "%", 1),
        new Sensor(0x5E, "Yakıt debisi", "Fuel rate", "L/h", 2), new Sensor(0x14, "Oksijen sensörü", "Oxygen sensor", "V", 2)
    );
}
