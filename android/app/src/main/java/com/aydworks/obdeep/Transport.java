package com.aydworks.obdeep;

import android.annotation.SuppressLint;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCallback;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.BluetoothSocket;
import android.bluetooth.BluetoothStatusCodes;
import android.content.Context;
import android.os.Build;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;

@SuppressLint("MissingPermission")
abstract class Transport implements Closeable {
    abstract void open() throws IOException;
    abstract String command(String text, int timeout) throws IOException;

    static Transport wifi(String host, int port) {
        Socket socket = new Socket();
        return new Stream(socket) {
            @Override void open() throws IOException {
                socket.connect(new InetSocketAddress(host, port), 6_000);
                streams(socket.getInputStream(), socket.getOutputStream());
            }
            @Override void setTimeout(int millis) throws IOException { socket.setSoTimeout(millis); }
        };
    }

    static Transport classic(BluetoothDevice device) throws IOException {
        BluetoothSocket socket = device.createRfcommSocketToServiceRecord(UUID.fromString("00001101-0000-1000-8000-00805f9b34fb"));
        return new Stream(socket) {
            @Override void open() throws IOException {
                socket.connect();
                streams(socket.getInputStream(), socket.getOutputStream());
            }
            @Override void setTimeout(int millis) {}
        };
    }

    private abstract static class Stream extends Transport {
        private final Closeable connection;
        private InputStream input;
        private OutputStream output;

        Stream(Closeable connection) { this.connection = connection; }
        abstract void setTimeout(int millis) throws IOException;
        void streams(InputStream in, OutputStream out) { input = in; output = out; }

        @Override String command(String text, int timeout) throws IOException {
            setTimeout(timeout);
            output.write((text + "\r").getBytes(StandardCharsets.US_ASCII));
            output.flush();
            ByteArrayOutputStream buffer = new ByteArrayOutputStream();
            long expiry = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeout);
            while (buffer.size() < 32768 && System.nanoTime() < expiry) {
                int next = input.read();
                if (next == '>') return buffer.toString("US-ASCII");
                if (next < 0) throw new IOException("Adapter disconnected");
                buffer.write(next);
            }
            throw new IOException("Adapter reply limit exceeded");
        }

        @Override public void close() throws IOException { connection.close(); }
    }

    static final class Ble extends Transport {
        private static final UUID CONFIG = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
        private static final byte[] SIGNAL_END = new byte[0];
        /** Known ELM327 BLE layouts: service, write, notify. Ordered by how common they are on clones. */
        private static final String[][] LAYOUTS = {
            {"fff0", "fff2", "fff1"},
            {"ffe0", "ffe1", "ffe1"},
            {"ffe0", "ffe2", "ffe1"},
            {"18f0", "2af1", "2af0"},
            {"e7810a71-73ae-499d-8c15-faa9aef0c3f2", "bef8d6c9-9c21-4c9e-b632-bd58c1009f9f", "bef8d6c9-9c21-4c9e-b632-bd58c1009f9f"},
            {"6e400001-b5a3-f393-e0a9-e50e24dcca9e", "6e400002-b5a3-f393-e0a9-e50e24dcca9e", "6e400003-b5a3-f393-e0a9-e50e24dcca9e"},
            {"49535343-fe7d-4ae5-8fa9-9fafd205e455", "49535343-8841-43f4-a8d4-ecbe34729bb3", "49535343-1e4d-4bd9-ba61-23c647249616"},
            {"ffe5", "ffe9", "ffe4"},
            {"ae30", "ae01", "ae02"},
            {"ff00", "ff02", "ff01"},
        };
        /** Standard GATT services that never carry the serial link. */
        private static final String[] STANDARD = {"1800", "1801", "180a", "180f", "1805", "180d"};

        private final Context context;
        private final BluetoothDevice device;
        private volatile CountDownLatch ready = new CountDownLatch(1);
        private final LinkedBlockingQueue<byte[]> chunks = new LinkedBlockingQueue<>(256);
        private final Semaphore writing = new Semaphore(1);
        private volatile BluetoothGatt link;
        private volatile BluetoothGattCharacteristic write;
        private volatile BluetoothGattCharacteristic read;
        private volatile boolean active;
        private volatile int lastStatus;
        private volatile int mtu = 23;

        Ble(Context context, BluetoothDevice device) {
            this.context = context.getApplicationContext();
            this.device = device;
        }

        private static UUID uuid(String text) {
            return UUID.fromString(text.length() == 4 ? "0000" + text + "-0000-1000-8000-00805f9b34fb" : text);
        }

        private static boolean standard(UUID id) {
            for (String item : STANDARD) if (uuid(item).equals(id)) return true;
            return false;
        }

        private static boolean canWrite(BluetoothGattCharacteristic item) {
            return (item.getProperties() & (BluetoothGattCharacteristic.PROPERTY_WRITE | BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE)) != 0;
        }

        private static boolean canNotify(BluetoothGattCharacteristic item) {
            return (item.getProperties() & (BluetoothGattCharacteristic.PROPERTY_NOTIFY | BluetoothGattCharacteristic.PROPERTY_INDICATE)) != 0;
        }

        /** A known layout first, otherwise any non-standard service with a writable and a notifying characteristic. */
        static BluetoothGattCharacteristic[] pick(java.util.List<BluetoothGattService> services) {
            for (String[] layout : LAYOUTS) {
                for (BluetoothGattService service : services) {
                    if (!service.getUuid().equals(uuid(layout[0]))) continue;
                    BluetoothGattCharacteristic tx = service.getCharacteristic(uuid(layout[1]));
                    BluetoothGattCharacteristic rx = service.getCharacteristic(uuid(layout[2]));
                    if (tx != null && rx != null && canWrite(tx) && canNotify(rx)) return new BluetoothGattCharacteristic[]{tx, rx};
                }
            }
            for (BluetoothGattService service : services) {
                if (standard(service.getUuid())) continue;
                BluetoothGattCharacteristic tx = null, rx = null;
                for (BluetoothGattCharacteristic item : service.getCharacteristics()) {
                    if (canWrite(item) && canNotify(item)) return new BluetoothGattCharacteristic[]{item, item};
                    if (tx == null && canWrite(item)) tx = item;
                    if (rx == null && canNotify(item)) rx = item;
                }
                if (tx != null && rx != null) return new BluetoothGattCharacteristic[]{tx, rx};
            }
            return null;
        }

        private final BluetoothGattCallback callback = new BluetoothGattCallback() {
            @Override public void onConnectionStateChange(BluetoothGatt gatt, int status, int state) {
                lastStatus = status;
                if (status != BluetoothGatt.GATT_SUCCESS || state == BluetoothProfile.STATE_DISCONNECTED) { lost(); return; }
                if (state == BluetoothProfile.STATE_CONNECTED) {
                    // A bigger MTU helps BLE 4.2+ adapters; BLE 4.0 clones answer with 23 and keep 20-byte writes.
                    if (!gatt.requestMtu(185) && !gatt.discoverServices()) lost();
                }
            }

            @Override public void onMtuChanged(BluetoothGatt gatt, int value, int status) {
                if (status == BluetoothGatt.GATT_SUCCESS) mtu = value;
                if (!gatt.discoverServices()) lost();
            }

            @Override public void onServicesDiscovered(BluetoothGatt gatt, int status) {
                if (status != BluetoothGatt.GATT_SUCCESS) { lost(); return; }
                BluetoothGattCharacteristic[] pair = pick(gatt.getServices());
                if (pair == null) { lost(); return; }
                write = pair[0];
                read = pair[1];
                gatt.setCharacteristicNotification(read, true);
                BluetoothGattDescriptor descriptor = read.getDescriptor(CONFIG);
                if (descriptor == null) {
                    // Some clones notify without a configuration descriptor.
                    active = true;
                    ready.countDown();
                    return;
                }
                boolean notify = (read.getProperties() & BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0;
                byte[] value = notify ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE : BluetoothGattDescriptor.ENABLE_INDICATION_VALUE;
                boolean queued;
                if (Build.VERSION.SDK_INT >= 33) queued = gatt.writeDescriptor(descriptor, value) == BluetoothStatusCodes.SUCCESS;
                else {
                    descriptor.setValue(value);
                    queued = gatt.writeDescriptor(descriptor);
                }
                if (!queued) { active = true; ready.countDown(); }
            }

            @Override public void onDescriptorWrite(BluetoothGatt gatt, BluetoothGattDescriptor descriptor, int status) {
                // Clones often reject the descriptor write but notify anyway; the ATZ handshake decides.
                active = true;
                ready.countDown();
            }

            @Override public void onCharacteristicWrite(BluetoothGatt gatt, BluetoothGattCharacteristic item, int status) {
                releaseWrite();
            }

            @Override public void onCharacteristicChanged(BluetoothGatt gatt, BluetoothGattCharacteristic item, byte[] value) {
                if (item.equals(read) && !chunks.offer(value.clone())) lost();
            }

            @Override public void onCharacteristicChanged(BluetoothGatt gatt, BluetoothGattCharacteristic item) {
                if (Build.VERSION.SDK_INT < 33 && item.getValue() != null) onCharacteristicChanged(gatt, item, item.getValue());
            }
        };

        /** Binary lock: a late or duplicate callback must never raise the permit count above one. */
        private void releaseWrite() {
            synchronized (writing) {
                if (writing.availablePermits() == 0) writing.release();
            }
        }

        private void lost() {
            active = false;
            ready.countDown();
            releaseWrite();
            chunks.clear();
            chunks.offer(SIGNAL_END);
        }

        @Override void open() throws IOException {
            for (int attempt = 0; ; attempt++) {
                ready = new CountDownLatch(1);
                lastStatus = 0;
                link = device.connectGatt(context, false, callback, BluetoothDevice.TRANSPORT_LE);
                if (link == null) throw new IOException("BLE unavailable");
                try {
                    if (ready.await(15, TimeUnit.SECONDS) && active) return;
                } catch (InterruptedException error) {
                    Thread.currentThread().interrupt();
                    throw new IOException(error);
                }
                BluetoothGatt failed = link;
                link = null;
                if (failed != null) { failed.disconnect(); failed.close(); }
                // GATT_ERROR 133 is the classic transient Android failure; one clean retry usually fixes it.
                if (attempt >= 1 || lastStatus != 133) throw new IOException("BLE adapter profile unavailable");
                try { Thread.sleep(600); } catch (InterruptedException error) { Thread.currentThread().interrupt(); throw new IOException(error); }
            }
        }

        private void send(BluetoothGatt gatt, BluetoothGattCharacteristic characteristic, byte[] data, int type) throws IOException {
            try {
                // Never write without the lock: a missing write callback fails this command instead of letting two
                // GATT writes overlap. The permit is restored (at most one) so the next command can go out cleanly.
                if (!writing.tryAcquire(1500, TimeUnit.MILLISECONDS)) {
                    releaseWrite();
                    throw new IOException("BLE write timed out");
                }
            } catch (InterruptedException error) {
                Thread.currentThread().interrupt();
                throw new IOException(error);
            }
            boolean sent;
            if (Build.VERSION.SDK_INT >= 33) {
                sent = gatt.writeCharacteristic(characteristic, data, type) == BluetoothStatusCodes.SUCCESS;
            } else {
                characteristic.setWriteType(type);
                characteristic.setValue(data);
                sent = gatt.writeCharacteristic(characteristic);
            }
            if (!sent) { releaseWrite(); throw new IOException("BLE transmit failed"); }
        }

        @Override String command(String text, int timeout) throws IOException {
            BluetoothGatt gatt = link;
            BluetoothGattCharacteristic characteristic = write;
            if (!active || gatt == null || characteristic == null) throw new IOException("BLE disconnected");
            byte[] request = (text + "\r").getBytes(StandardCharsets.US_ASCII);
            chunks.clear();
            // Prefer write-without-response: many clones never acknowledge writes with response.
            int type = (characteristic.getProperties() & BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0
                ? BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE : BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT;
            int limit = Math.max(20, Math.min(mtu - 3, 180));
            for (int offset = 0; offset < request.length; offset += limit) {
                send(gatt, characteristic, java.util.Arrays.copyOfRange(request, offset, Math.min(request.length, offset + limit)), type);
            }
            ByteArrayOutputStream reply = new ByteArrayOutputStream();
            long expiry = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeout);
            try {
                while (reply.size() < 32768 && active) {
                    long remaining = expiry - System.nanoTime();
                    if (remaining <= 0) break;
                    byte[] chunk = chunks.poll(remaining, TimeUnit.NANOSECONDS);
                    if (chunk == null || chunk == SIGNAL_END) break;
                    for (byte value : chunk) {
                        if (value == '>') return reply.toString("US-ASCII");
                        // Clones pad notifications with NUL bytes; keep printable ASCII and line breaks.
                        if (value == '\r' || value == '\n' || (value >= 32 && value <= 126)) reply.write(value);
                    }
                }
            } catch (InterruptedException error) {
                Thread.currentThread().interrupt();
                throw new IOException(error);
            }
            throw new IOException("BLE reply was incomplete");
        }

        @Override public void close() {
            lost();
            BluetoothGatt gatt = link;
            link = null;
            if (gatt != null) {
                gatt.disconnect();
                gatt.close();
            }
        }
    }
}
