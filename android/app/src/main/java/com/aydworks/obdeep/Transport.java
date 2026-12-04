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
        private final Context context;
        private final BluetoothDevice device;
        private final CountDownLatch ready = new CountDownLatch(1);
        private final LinkedBlockingQueue<byte[]> chunks = new LinkedBlockingQueue<>(128);
        private volatile BluetoothGatt link;
        private volatile BluetoothGattCharacteristic write;
        private volatile BluetoothGattCharacteristic read;
        private volatile boolean active;

        Ble(Context context, BluetoothDevice device) {
            this.context = context.getApplicationContext();
            this.device = device;
        }

        private final BluetoothGattCallback callback = new BluetoothGattCallback() {
            @Override public void onConnectionStateChange(BluetoothGatt gatt, int status, int state) {
                if (status != BluetoothGatt.GATT_SUCCESS || state == BluetoothProfile.STATE_DISCONNECTED) lost();
                else if (state == BluetoothProfile.STATE_CONNECTED && !gatt.discoverServices()) lost();
            }

            @Override public void onServicesDiscovered(BluetoothGatt gatt, int status) {
                if (status != BluetoothGatt.GATT_SUCCESS) { lost(); return; }
                String[][] profiles = {{"0000fff0-0000-1000-8000-00805f9b34fb", "0000fff2-0000-1000-8000-00805f9b34fb", "0000fff1-0000-1000-8000-00805f9b34fb"},
                    {"6e400001-b5a3-f393-e0a9-e50e24dcca9e", "6e400002-b5a3-f393-e0a9-e50e24dcca9e", "6e400003-b5a3-f393-e0a9-e50e24dcca9e"}};
                for (String[] profile : profiles) {
                    BluetoothGattService service = gatt.getService(UUID.fromString(profile[0]));
                    if (service == null) continue;
                    BluetoothGattCharacteristic tx = service.getCharacteristic(UUID.fromString(profile[1]));
                    BluetoothGattCharacteristic rx = service.getCharacteristic(UUID.fromString(profile[2]));
                    if (tx == null || rx == null) continue;
                    BluetoothGattDescriptor descriptor = rx.getDescriptor(CONFIG);
                    if (descriptor == null || !gatt.setCharacteristicNotification(rx, true)) continue;
                    boolean notify = (rx.getProperties() & BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0;
                    byte[] value = notify ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE : BluetoothGattDescriptor.ENABLE_INDICATION_VALUE;
                    write = tx;
                    read = rx;
                    if (Build.VERSION.SDK_INT >= 33) {
                        if (gatt.writeDescriptor(descriptor, value) != BluetoothStatusCodes.SUCCESS) lost();
                    } else {
                        descriptor.setValue(value);
                        if (!gatt.writeDescriptor(descriptor)) lost();
                    }
                    return;
                }
                lost();
            }

            @Override public void onDescriptorWrite(BluetoothGatt gatt, BluetoothGattDescriptor descriptor, int status) {
                active = status == BluetoothGatt.GATT_SUCCESS;
                ready.countDown();
            }

            @Override public void onCharacteristicChanged(BluetoothGatt gatt, BluetoothGattCharacteristic item, byte[] value) {
                if (item.equals(read) && !chunks.offer(value.clone())) lost();
            }

            @Override public void onCharacteristicChanged(BluetoothGatt gatt, BluetoothGattCharacteristic item) {
                if (Build.VERSION.SDK_INT < 33 && item.getValue() != null) onCharacteristicChanged(gatt, item, item.getValue());
            }
        };

        private void lost() {
            active = false;
            ready.countDown();
            chunks.clear();
            chunks.offer(SIGNAL_END);
        }

        @Override void open() throws IOException {
            link = device.connectGatt(context, false, callback, BluetoothDevice.TRANSPORT_LE);
            if (link == null) throw new IOException("BLE unavailable");
            try {
                if (!ready.await(12, TimeUnit.SECONDS) || !active) throw new IOException("BLE adapter profile unavailable");
            } catch (InterruptedException error) {
                Thread.currentThread().interrupt();
                throw new IOException(error);
            }
        }

        @Override String command(String text, int timeout) throws IOException {
            BluetoothGatt gatt = link;
            BluetoothGattCharacteristic characteristic = write;
            if (!active || gatt == null || characteristic == null) throw new IOException("BLE disconnected");
            byte[] request = (text + "\r").getBytes(StandardCharsets.US_ASCII);
            chunks.clear();
            int type = (characteristic.getProperties() & BluetoothGattCharacteristic.PROPERTY_WRITE) != 0
                ? BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT : BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE;
            boolean sent;
            if (Build.VERSION.SDK_INT >= 33) {
                sent = gatt.writeCharacteristic(characteristic, request, type) == BluetoothStatusCodes.SUCCESS;
            } else {
                characteristic.setWriteType(type);
                characteristic.setValue(request);
                sent = gatt.writeCharacteristic(characteristic);
            }
            if (!sent) throw new IOException("BLE transmit failed");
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
                        reply.write(value);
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
