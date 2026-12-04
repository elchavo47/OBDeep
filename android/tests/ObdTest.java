package com.aydworks.obdeep;

import java.io.IOException;
import java.util.Collections;

public final class ObdTest {
    public static void main(String[] args) throws Exception {
        check(Obd.supported(Obd.payloads("41 00 BE 3E B8 13\r>", "0100", 0x41, 0), 0).get(13));
        check(Obd.codes(Obd.parse("01330000"), false).equals(Collections.singleton("P0133")));
        check(Obd.codes(Obd.parse("010300"), true).equals(Collections.singleton("P0300")));
        check(Obd.payloads("008\r0:430303000133\r1:D0160000000000\r>", "03", 0x43).get(0).length == 7);
        check(Obd.SENSORS.get(1).read(Obd.parse("1F40")) == 2000);
        try {
            Obd.payloads("7F0411\r>", "04", 0x44);
            throw new AssertionError("Negative response accepted");
        } catch (IOException expected) {}
        System.out.println("6 Android JVM decoder checks passed.");
    }
    private static void check(boolean condition) {
        if (!condition) throw new AssertionError("Unexpected decoded response");
    }
}
