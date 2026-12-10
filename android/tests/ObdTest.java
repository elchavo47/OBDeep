package com.aydworks.obdeep;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.BitSet;
import java.util.Collections;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/** Run from the repository root; replays the same ELM327 sessions as Tests/TranscriptTests.swift. */
public final class ObdTest {
    private static int checks;

    public static void main(String[] args) throws Exception {
        check(Obd.supported(Obd.payloads("41 00 BE 3E B8 13\r>", "0100", 0x41, 0), 0).get(13));
        check(Obd.codes(Obd.parse("01330000"), false).equals(Collections.singleton("P0133")));
        check("diesel".equals(Obd.fuelKind(4)) && "diesel".equals(Obd.fuelKind(19)) && "diesel".equals(Obd.fuelKind(23)));
        check("petrol".equals(Obd.fuelKind(1)) && "petrol".equals(Obd.fuelKind(5)) && "petrol".equals(Obd.fuelKind(17)));
        check(Obd.fuelKind(0) == null && Obd.fuelKind(8) == null && Obd.fuelKind(200) == null);
        check(Obd.codes(Obd.parse("010300"), true).equals(Collections.singleton("P0300")));
        check(Obd.payloads("008\r0:430303000133\r1:D0160000000000\r>", "03", 0x43).get(0).length == 7);
        check(Obd.SENSORS.get(1).read(Obd.parse("1F40")) == 2000);
        rejects(() -> Obd.payloads("7F0411\r>", "04", 0x44));

        // Recorded sessions (Tests/Fixtures/elm)
        String discovery = "can11_pid_discovery";
        List<byte[]> first = Obd.payloads(reply(discovery, "0100", 0), "0100", 0x41, 0);
        check(first.size() == 2);
        BitSet pids = Obd.supported(first, 0);
        for (int pid : new int[]{1, 4, 5, 12, 13, 32}) check(pids.get(pid));
        check(!pids.get(2));
        BitSet next = Obd.supported(Obd.payloads(reply(discovery, "0120", 0), "0120", 0x41, 0x20), 0x20);
        for (int pid : new int[]{1, 3, 14, 15, 16, 17, 18, 19, 20, 24, 28, 29, 32}) check(next.get(0x20 + pid));
        check(next.cardinality() == 13);

        byte[] status = Obd.payloads(reply(discovery, "0101", 0), "0101", 0x41, 0x01).get(0);
        check((status[0] & 0x80) != 0 && (status[0] & 0x7F) == 2);
        check(Math.abs(sensor(0x04).read(Obd.payloads(reply(discovery, "0104", 0), "0104", 0x41, 0x04).get(0)) - 128 * 100.0 / 255) < 0.01);
        check(sensor(0x05).read(Obd.payloads(reply(discovery, "0105", 0), "0105", 0x41, 0x05).get(0)) == 95);
        try {
            Obd.payloads(reply(discovery, "0103", 0), "0103", 0x41, 0x03);
            throw new AssertionError("NO DATA accepted");
        } catch (Obd.NoData expected) { checks++; }

        String dtcs = "can11_dtcs";
        check(Obd.codes(Obd.payloads(reply(dtcs, "03", 0), "03", 0x43).get(0), true).equals(new LinkedHashSet<>(List.of("P0301", "U0123"))));
        check(Obd.codes(Obd.payloads(reply(dtcs, "07", 0), "07", 0x47).get(0), true).equals(Set.of("P0420")));
        check(Obd.codes(Obd.payloads(reply(dtcs, "0A", 0), "0A", 0x4A).get(0), true).isEmpty());

        // Android has no VIN decoder yet: check the frames assemble into the VIN bytes.
        byte[] can = Obd.payloads(reply("can11_vin", "0902", 0), "0902", 0x49, 0x02).get(0);
        check(can.length == 18 && can[0] == 1 && new String(can, 1, 17, StandardCharsets.US_ASCII).equals(VIN));
        StringBuilder kline = new StringBuilder();
        for (byte[] frame : Obd.payloads(reply("iso9141_vin", "0902", 0), "0902", 0x49, 0x02)) {
            for (int i = 1; i < frame.length; i++) if (frame[i] != 0) kline.append((char) frame[i]);
        }
        check(kline.toString().equals(VIN));

        // K-line adapters print BUS INIT before the first reply (iso9141_vin.txt, headers off).
        check(Obd.supported(Obd.payloads("0100\rSEARCHING...\rBUS INIT: ...OK\r41 00 BE 3E B8 11\r>", "0100", 0x41, 0), 0).get(12));

        for (int i = 0; i < 3; i++) {
            String raw = reply("can11_bus_errors", "0100", i);
            rejects(() -> Obd.payloads(raw, "0100", 0x41, 0));
        }
        rejects(() -> Obd.payloads(reply("can11_adapter_errors", "0100", 0), "0100", 0x41, 0));

        System.out.println(checks + " Android JVM decoder checks passed.");
    }

    private static final String VIN = "1HGBH41JXMN109186";

    private static Obd.Sensor sensor(int id) {
        return Obd.SENSORS.stream().filter(s -> s.id() == id).findFirst().orElseThrow();
    }

    /** Reply to the n-th TX of a command in a fixture, RX lines joined with CR and closed with the prompt. */
    private static String reply(String name, String command, int occurrence) throws IOException {
        List<String> replies = new ArrayList<>();
        String current = null;
        StringBuilder lines = new StringBuilder();
        for (String line : Files.readAllLines(Path.of("Tests/Fixtures/elm", name + ".txt"), StandardCharsets.UTF_8)) {
            if (line.startsWith("TX ")) {
                current = line.substring(3);
                lines.setLength(0);
            } else if (line.startsWith("RX") && current != null) {
                lines.append(line.substring(2).trim()).append('\r');
            } else if (line.equals(">") && current != null) {
                if (current.equals(command)) replies.add(lines + ">");
                current = null;
            }
        }
        if (occurrence >= replies.size()) throw new AssertionError("Missing " + command + " in " + name);
        return replies.get(occurrence);
    }

    private interface Call { void run() throws IOException; }

    private static void rejects(Call call) {
        try {
            call.run();
        } catch (IOException expected) {
            checks++;
            return;
        }
        throw new AssertionError("Invalid response accepted");
    }

    private static void check(boolean condition) {
        if (!condition) throw new AssertionError("Unexpected decoded response");
        checks++;
    }
}
