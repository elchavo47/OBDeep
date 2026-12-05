package com.aydworks.obdeep;

import java.io.IOException;
import java.util.ArrayList;
import java.util.BitSet;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

final class VehicleSession implements AutoCloseable {
    interface Factory { Transport make() throws IOException; }
    interface Observer {
        void state(boolean ready, String adapter, String protocol, String problem);
        void live(BitSet supported, Map<Integer, Double> data, int latency);
        void scan(int current, List<String> results, boolean done);
    }

    private final ScheduledExecutorService worker = Executors.newSingleThreadScheduledExecutor();
    private final ScheduledExecutorService watchdog = Executors.newSingleThreadScheduledExecutor();
    private final Observer observer;
    private volatile Transport link;
    private volatile long generation;
    private volatile boolean running = true;
    private volatile boolean ready;
    private final AtomicBoolean scanQueued = new AtomicBoolean();
    private final AtomicBoolean cancel = new AtomicBoolean();
    private String protocol = "";
    private String name = "";
    private BitSet supported = new BitSet();
    private final Map<Integer, Double> data = new HashMap<>();
    private int latency;
    private int step;
    private ScheduledFuture<?> poll;

    VehicleSession(Observer observer) { this.observer = observer; }

    void connect(Factory factory, String label, boolean retry) {
        disconnect();
        long id = generation;
        worker.execute(() -> start(factory, label, retry, id, 0));
    }

    private void start(Factory factory, String label, boolean retry, long id, int attempt) {
        if (id != generation) return;
        try {
            name = label;
            observer.state(false, label, "", null);
            Transport adapter = factory.make();
            synchronized (this) {
                if (id != generation) { adapter.close(); return; }
                link = adapter;
            }
            bounded(adapter, 16000, () -> { adapter.open(); return ""; });
            handshake(id);
            supported = new BitSet();
            data.clear();
            for (int base = 0; base <= 0x40; base += 32) {
                String request = String.format(Locale.ROOT, "01%02X", base);
                supported.or(Obd.supported(ask(request, 11000, 0x41, base), base));
                if (!supported.get(base + 32)) break;
            }
            protocol = command("ATDPN", 3500).trim().toUpperCase(Locale.ROOT);
            if (protocol.length() == 2 && protocol.startsWith("A")) protocol = protocol.substring(1);
            if (id != generation) return;
            ready = true;
            step = 0;
            observer.state(true, name, protocol, null);
            poll = worker.scheduleWithFixedDelay(() -> poll(id, factory, retry), 0, 240, TimeUnit.MILLISECONDS);
        } catch (IOException | SecurityException failure) {
            failed(id, factory, label, retry, attempt, failure);
        }
    }

    /**
     * ELM327 setup that also works with cheap clones: the first command after connecting is often lost,
     * ATZ may answer with any banner (or nothing) and v1.x clones answer "?" to ATS0/ATL0.
     * Only echo-off and the protocol selection must succeed.
     */
    private void handshake(long id) throws IOException {
        quiet("", 2000);
        String reset = quiet("ATZ", 6000);
        if (reset.trim().isEmpty()) reset = quiet("ATWS", 4000);
        try { Thread.sleep(700); } catch (InterruptedException error) { Thread.currentThread().interrupt(); throw new IOException(error); }
        if (id != generation) throw new IOException("Cancelled");
        boolean echoOff = false;
        for (int i = 0; i < 3 && !echoOff; i++) echoOff = quiet("ATE0", 3000).contains("OK");
        if (!echoOff) throw new IOException(reset.trim().isEmpty() ? "Adapter did not answer" : "Adapter setup failed");
        for (String request : new String[]{"ATL0", "ATS0", "ATH0", "ATAT1"}) quiet(request, 3000);
        if (!command("ATSP0", 3500).contains("OK")) throw new IOException("Adapter setup failed");
    }

    /** A command whose failure is tolerated during setup. */
    private String quiet(String request, int timeout) {
        try { return command(request, timeout); } catch (IOException ignored) { return ""; }
    }

    private void failed(long id, Factory factory, String label, boolean retry, int attempt, Exception failure) {
        if (id != generation) return;
        if (poll != null) poll.cancel(false);
        release();
        ready = false;
        data.clear();
        observer.live(new BitSet(), Collections.emptyMap(), 0);
        observer.state(false, label, "", failure.getMessage());
        if (retry && running && attempt < 3) {
            worker.schedule(() -> start(factory, label, true, id, attempt + 1), 1L << attempt, TimeUnit.SECONDS);
        }
    }

    private void poll(long id, Factory factory, boolean retry) {
        if (id != generation || link == null || !ready || !running || scanQueued.get()) return;
        try {
            update(Obd.SENSORS.get(0));
            update(Obd.SENSORS.get(1));
            if (Obd.SENSORS.size() > 2) {
                update(Obd.SENSORS.get(2 + step % (Obd.SENSORS.size() - 2)));
                step = (step + 1) % 120000;
            }
            if (step % 12 == 0) {
                String voltage = command("ATRV", 3500).trim().replace("V", "");
                try { data.put(-1, Double.parseDouble(voltage)); }
                catch (NumberFormatException ignored) { data.remove(-1); }
            }
            if (id == generation) observer.live((BitSet) supported.clone(), new HashMap<>(data), latency);
        } catch (IOException failure) {
            failed(id, factory, name, retry, 0, failure);
        }
    }

    private void update(Obd.Sensor sensor) throws IOException {
        if (!supported.get(sensor.id())) return;
        String reply = command(sensor.command(), 3200);
        try {
            List<byte[]> frames = Obd.payloads(reply, sensor.command(), 0x41, sensor.id());
            double first = sensor.read(frames.get(0));
            for (byte[] frame : frames) {
                if (sensor.read(frame) != first) { data.remove(sensor.id()); return; }
            }
            data.put(sensor.id(), first);
        } catch (IOException failure) { data.remove(sensor.id()); }
    }

    void scan(boolean clear) {
        if (!ready || !scanQueued.compareAndSet(false, true)) return;
        cancel.set(false);
        long id = generation;
        worker.execute(() -> diagnostic(clear, id));
    }

    private void diagnostic(boolean clear, long id) {
        List<String> result = new ArrayList<>();
        boolean commandSent = false;
        try {
            if (!active(id)) return;
            if (clear) {
                for (int i = 0; i < 2; i++) {
                    Obd.Sensor sensor = Obd.SENSORS.get(i);
                    if (!supported.get(sensor.id())) throw new IOException("Vehicle state could not be verified");
                    for (byte[] sample : ask(sensor.command(), 3500, 0x41, sensor.id())) {
                        if (sensor.read(sample) != 0) throw new IOException("Vehicle must be stationary, engine off");
                    }
                }
                if (!active(id) || !running) return;
                commandSent = true;
                ask("04", 5000, 0x44);
            }
            if (!active(id)) return;
            String readiness = command("0101", 3500);
            try {
                boolean mil = false;
                for (byte[] frame : Obd.payloads(readiness, "0101", 0x41, 0x01)) {
                    if (frame.length != 4) throw new IOException("Invalid readiness");
                    mil |= (frame[0] & 128) != 0;
                }
                result.add(mil ? "MIL: ON" : "MIL: OFF");
            } catch (IOException ignored) { result.add("MIL: —"); }
            String[] modes = {"03", "07", "0A"};
            int[] responses = {0x43, 0x47, 0x4A};
            boolean can = java.util.Arrays.asList("6", "7", "8", "9").contains(protocol);
            for (int i = 0; i < modes.length && active(id); i++) {
                String reply = command(modes[i], 5000);
                try {
                    List<byte[]> frames = Obd.payloads(reply, modes[i], responses[i]);
                    for (byte[] frame : frames) {
                        for (String code : Obd.codes(frame, can)) {
                            String line = modes[i] + " · " + code;
                            if (!result.contains(line)) result.add(line);
                        }
                    }
                } catch (IOException error) { result.add(modes[i] + " · —"); }
                observer.scan(i + 1, new ArrayList<>(result), false);
            }
            if (!active(id)) return;
            String reply = command("020200", 4500);
            try {
                for (byte[] frame : Obd.payloads(reply, "020200", 0x42, 0x02, 0x00)) {
                    for (String code : Obd.codes(frame, false)) result.add("Freeze Frame · " + code);
                }
            } catch (IOException ignored) {}
            if (commandSent) result.add("04 · ECU acknowledged");
            if (active(id)) observer.scan(4, result, true);
        } catch (IOException error) {
            if (id == generation) {
                result.add(commandSent ? "04 · Outcome uncertain" : error.getMessage());
                observer.scan(4, result, true);
            }
        } finally {
            if (id == generation && cancel.get()) {
                observer.scan(0, commandSent ? java.util.Arrays.asList("04 · Outcome uncertain") : java.util.Arrays.asList(), false);
            }
            if (id == generation) scanQueued.set(false);
        }
    }

    private boolean active(long id) { return !cancel.get() && id == generation; }
    void cancelScan() { cancel.set(true); }
    void foreground(boolean active) { running = active; }

    private List<byte[]> ask(String request, int timeout, int... prefix) throws IOException {
        return Obd.payloads(command(request, timeout), request, prefix);
    }

    private String command(String request, int timeout) throws IOException {
        Transport current = link;
        if (current == null) throw new IOException("Adapter disconnected");
        long start = System.nanoTime();
        // The transport enforces its own timeout; the watchdog only catches reads that block forever.
        String text = bounded(current, timeout + 1500, () -> current.command(request, timeout));
        latency = (int) TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - start);
        return text;
    }

    interface IO { String run() throws IOException; }

    private String bounded(Transport adapter, int timeout, IO action) throws IOException {
        AtomicBoolean outstanding = new AtomicBoolean(true);
        ScheduledFuture<?> timer = watchdog.schedule(() -> {
            if (outstanding.compareAndSet(true, false)) {
                try { adapter.close(); } catch (IOException ignored) {}
            }
        }, timeout, TimeUnit.MILLISECONDS);
        try { return action.run(); }
        finally {
            outstanding.set(false);
            timer.cancel(false);
        }
    }

    private synchronized void release() {
        Transport old = link;
        link = null;
        if (old != null) {
            try { old.close(); } catch (IOException ignored) {}
        }
    }

    synchronized void disconnect() {
        generation++;
        ready = false;
        scanQueued.set(false);
        cancel.set(true);
        if (poll != null) poll.cancel(false);
        release();
    }

    @Override public void close() {
        disconnect();
        worker.shutdownNow();
        watchdog.shutdownNow();
    }
}
