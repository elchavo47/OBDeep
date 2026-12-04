package com.aydworks.obdeep;

import android.Manifest;
import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.AlertDialog;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothManager;
import android.bluetooth.le.BluetoothLeScanner;
import android.bluetooth.le.ScanCallback;
import android.bluetooth.le.ScanResult;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.Gravity;
import android.view.HapticFeedbackConstants;
import android.view.View;
import android.view.WindowInsets;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.TextView;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.BitSet;
import java.util.Collections;
import java.util.Date;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

@SuppressLint("MissingPermission")
public final class MainActivity extends Activity implements VehicleSession.Observer {
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final Map<Integer, TextView> readouts = new HashMap<>();
    private final Map<String, BluetoothDevice> nearby = new LinkedHashMap<>();
    private final ArrayDeque<Double> points = new ArrayDeque<>();
    private SharedPreferences prefs;
    private VehicleSession engine;
    private BluetoothAdapter bluetooth;
    private BluetoothLeScanner scanner;
    private ScanCallback scanCallback;
    private LinearLayout root;
    private TextView connection;
    private TextView diagnosticLines;
    private ProgressBar progress;
    private Dial speed;
    private Dial rpm;
    private Plot plot;
    private TextView graphStats;
    private int page;
    private int plotPID = 13;
    private int panel, surface, accent, ink, muted;
    private boolean night, ready, opening;
    private String adapter = "", protocol = "", problem = "";
    private int latency;
    private BitSet available = new BitSet();
    private Map<Integer, Double> values = new HashMap<>();
    private List<String> diagnostic = new ArrayList<>();
    private boolean scanning, liveUI;
    private int completedSteps;

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        prefs = getSharedPreferences("obdeep", MODE_PRIVATE);
        BluetoothManager manager = getSystemService(BluetoothManager.class);
        bluetooth = manager == null ? null : manager.getAdapter();
        engine = new VehicleSession(this);
        plotPID = prefs.getInt("chart", 13);
        if (saved != null) page = saved.getInt("page");
        render();
    }

    @Override protected void onSaveInstanceState(Bundle state) {
        state.putInt("page", page);
        super.onSaveInstanceState(state);
    }

    @Override protected void onStart() { super.onStart(); liveUI = true; engine.foreground(true); }
    @Override protected void onStop() { liveUI = false; engine.foreground(false); stopBle(); super.onStop(); }
    @Override protected void onDestroy() { engine.close(); ui.removeCallbacksAndMessages(null); super.onDestroy(); }

    private String t(String tr, String en) { return prefs.getBoolean("english", false) ? en : tr; }
    private int dp(float size) { return Math.round(size * getResources().getDisplayMetrics().density); }

    private void colors() {
        int mode = prefs.getInt("theme", 0);
        night = mode == 2 || (mode == 0 && (getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES);
        surface = night ? 0xFF080B12 : 0xFFF4F6F9;
        panel = night ? 0xFF111722 : 0xFFFFFFFF;
        ink = night ? 0xFFF8FAFC : 0xFF101827;
        muted = night ? 0xFF94A3B8 : 0xFF64748B;
        accent = night ? 0xFF60A5FA : 0xFF2563EB;
    }

    private void render() {
        colors();
        readouts.clear();
        speed = null;
        rpm = null;
        plot = null;
        root = column(0);
        root.setBackgroundColor(surface);
        root.setOnApplyWindowInsetsListener((view, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                android.graphics.Insets bars = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                view.setPadding(bars.left, bars.top, bars.right, bars.bottom);
            } else {
                view.setPadding(insets.getSystemWindowInsetLeft(), insets.getSystemWindowInsetTop(), insets.getSystemWindowInsetRight(), insets.getSystemWindowInsetBottom());
            }
            return insets;
        });
        setContentView(root);
        root.requestApplyInsets();
        LinearLayout header = row();
        header.setPadding(dp(18), dp(10), dp(18), dp(10));
        ImageView logo = new ImageView(this);
        logo.setImageResource(R.drawable.brand);
        logo.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        header.addView(logo, new LinearLayout.LayoutParams(dp(38), dp(38)));
        TextView brand = label("OBDeep", 26, true);
        brand.setPadding(dp(9), 0, 0, 0);
        header.addView(brand, new LinearLayout.LayoutParams(0, -2, 1));
        header.addView(action(ready ? t("Bağlı", "Connected") : t("Bağlan", "Connect"), this::connectionDialog));
        root.addView(header);
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        LinearLayout content = column(16);
        scroll.addView(content);
        root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
        if (page == 0) dashboard(content);
        else if (page == 1) diagnostics(content);
        else if (page == 2) coding(content);
        else settings(content);
        LinearLayout bar = row();
        bar.setPadding(dp(8), dp(4), dp(8), dp(4));
        bar.setBackgroundColor(panel);
        String[] names = {t("Ana Sayfa", "Home"), "DTC", t("Kodlama", "Coding"), t("Ayarlar", "Settings")};
        for (int index = 0; index < names.length; index++) {
            int selected = index;
            TextView item = action(names[index], () -> { page = selected; render(); });
            if (index == page) item.setBackground(background(night ? 0xFF1B3150 : 0xFFE6EEFF));
            item.setSelected(index == page);
            bar.addView(item, new LinearLayout.LayoutParams(0, dp(48), 1));
        }
        root.addView(bar);
    }

    private void dashboard(LinearLayout main) {
        main.addView(label(activeTitle(t("Gösterge paneli", "Instrument cluster")), 30, true));
        LinearLayout status = card(main);
        connection = label("", 14, false);
        status.addView(connection);
        status.addView(action(t("Adaptör ayarları", "Adapter settings"), this::connectionDialog));
        LinearLayout instruments = row();
        boolean imperial = prefs.getBoolean("imperial", false);
        speed = new Dial(this, night, t("HIZ", "SPEED"), imperial ? "mph" : "km/h", imperial ? 160 : 240, 0, prefs.getBoolean("animation", true));
        rpm = new Dial(this, night, t("DEVİR", "ENGINE"), "rpm", 8000, activeRedline(), prefs.getBoolean("animation", true));
        instruments.addView(speed, new LinearLayout.LayoutParams(0, dp(190), 1));
        instruments.addView(rpm, new LinearLayout.LayoutParams(0, dp(190), 1));
        main.addView(instruments);
        LinearLayout graph = card(main);
        graph.addView(action(t("Canlı grafik · Sensör seç", "Live chart · Choose sensor"), this::choosePlot));
        plot = new Plot();
        graph.addView(plot, new LinearLayout.LayoutParams(-1, dp(116)));
        graphStats = label("", 13, false);
        graph.addView(graphStats);
        LinearLayout sensors = card(main);
        sensors.addView(label(t("Sensörler", "Sensors"), 19, true));
        for (Obd.Sensor sensor : Obd.SENSORS) {
            LinearLayout line = row();
            line.addView(label(t(sensor.tr(), sensor.en()), 14, false), new LinearLayout.LayoutParams(0, dp(40), 1));
            TextView output = label("—", 14, true);
            line.addView(output);
            sensors.addView(line);
            readouts.put(sensor.id(), output);
        }
        LinearLayout line = row();
        line.addView(label(t("Adaptör voltajı", "Adapter voltage"), 14, false), new LinearLayout.LayoutParams(0, dp(40), 1));
        TextView voltage = label("—", 14, true);
        line.addView(voltage);
        sensors.addView(line);
        readouts.put(-1, voltage);
        refresh();
    }

    private void diagnostics(LinearLayout main) {
        main.addView(label(t("Arıza teşhisi", "Diagnostics"), 30, true));
        LinearLayout box = card(main);
        TextView begin = action(t("Taramayı başlat", "Start scan"), () -> startScan(false));
        begin.setEnabled(ready && !scanning);
        box.addView(begin);
        TextView clear = action(t("Kodları sil", "Clear codes"), this::confirmClear);
        clear.setEnabled(ready && !scanning);
        box.addView(clear);
        if (scanning) {
            progress = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
            progress.setMax(4);
            progress.setProgress(completedSteps);
            box.addView(progress, new LinearLayout.LayoutParams(-1, dp(24)));
            box.addView(action(t("Taramayı durdur", "Stop scan"), engine::cancelScan));
        }
        diagnosticLines = label(diagnostic.isEmpty() ? t("Standart kayıtlı, bekleyen ve kalıcı arıza kodları.", "Stored, pending, and permanent generic codes.")
            : String.join("\n", diagnostic), 15, false);
        box.addView(diagnosticLines);
        LinearLayout history = card(main);
        history.addView(label(t("Tarama geçmişi", "Scan history"), 19, true));
        JSONArray reports = json(historyKey());
        for (int i = 0; i < reports.length(); i++) {
            JSONObject item = reports.optJSONObject(i);
            if (item == null) continue;
            history.addView(action(item.optString("date"), () -> new AlertDialog.Builder(this)
                .setTitle(item.optString("date")).setMessage(item.optString("result")).setPositiveButton(android.R.string.ok, null).show()));
        }
        if (reports.length() > 0) history.addView(action(t("Geçmişi sil", "Clear history"), () -> new AlertDialog.Builder(this)
            .setMessage(t("Tarama geçmişi silinsin mi?", "Delete scan history?")).setNegativeButton(android.R.string.cancel, null)
            .setPositiveButton(android.R.string.ok, (dialog, which) -> { prefs.edit().remove(historyKey()).apply(); render(); }).show()));
    }

    private void startScan(boolean clear) {
        if (!ready || scanning) return;
        scanning = true;
        completedSteps = 0;
        diagnostic = new ArrayList<>();
        if (page == 1) render();
        engine.scan(clear);
    }

    private void confirmClear() {
        new AlertDialog.Builder(this).setTitle(t("Arıza bilgileri silinsin mi?", "Clear diagnostic information?"))
            .setMessage(t("Aracı durdur, motoru kapat ve kontağı açık bırak. Freeze Frame ve emisyon hazırlığı sıfırlanabilir.",
                "Stop the vehicle, switch the engine off, and leave ignition on. Freeze frame and emissions readiness may reset."))
            .setNegativeButton(android.R.string.cancel, null)
            .setPositiveButton(t("Sil ve tekrar tara", "Clear and rescan"), (dialog, which) -> startScan(true)).show();
    }

    private void coding(LinearLayout main) {
        main.addView(label(t("Kodlama", "Coding"), 30, true));
        LinearLayout box = card(main);
        box.addView(label(t("Kodlama kullanıma kapalı", "Coding is disabled"), 22, true));
        box.addView(label(activeTitle(t("Araç seçilmedi", "No vehicle selected")), 15, false));
        box.addView(label(t("Bu sürümde doğrulanmış üretici kodlama tanımı bulunmuyor.",
            "This version has no verified manufacturer coding definition."), 14, false));
    }

    private void settings(LinearLayout main) {
        main.addView(label(t("Ayarlar", "Settings"), 30, true));
        LinearLayout garage = card(main);
        garage.addView(label(t("Garajım", "Garage"), 19, true));
        JSONArray cars = json("garage");
        for (int i = 0; i < cars.length(); i++) {
            JSONObject car = cars.optJSONObject(i);
            if (car == null) continue;
            int index = i;
            String id = car.optString("id");
            String label = car.optString("title");
            garage.addView(action(label + (id.equals(prefs.getString("active", "")) ? " ✓" : ""),
                () -> new AlertDialog.Builder(this).setTitle(label)
                    .setItems(new String[]{t("Aktif araç yap", "Set active"), t("Düzenle", "Edit"), t("Sil", "Delete")},
                        (dialog, option) -> {
                            if (option == 0) { endConnection(); prefs.edit().putString("active", id).apply(); render(); }
                            else if (option == 1) editVehicle(index, car);
                            else new AlertDialog.Builder(this).setMessage(t("Araç ve taramaları silinsin mi?", "Delete vehicle and scans?"))
                                .setNegativeButton(android.R.string.cancel, null)
                                .setPositiveButton(android.R.string.ok, (confirm, which) -> {
                                    JSONArray current = json("garage");
                                    current.remove(index);
                                    SharedPreferences.Editor update = prefs.edit().putString("garage", current.toString()).remove("reports_" + id);
                                    if (id.equals(prefs.getString("active", ""))) { endConnection(); update.remove("active"); }
                                    update.apply();
                                    render();
                                }).show();
                        }).show()));
        }
        garage.addView(action(t("Araç ekle", "Add vehicle"), () -> editVehicle(-1, new JSONObject())));
        LinearLayout appearance = card(main);
        appearance.addView(label(t("Görünüm ve birimler", "Appearance and units"), 19, true));
        appearance.addView(action(t("Tema", "Theme"), () -> new AlertDialog.Builder(this).setTitle(t("Tema", "Theme"))
            .setSingleChoiceItems(new String[]{t("Sistem", "System"), t("Gündüz", "Light"), t("Gece", "Dark")}, prefs.getInt("theme", 0),
                (dialog, which) -> { prefs.edit().putInt("theme", which).apply(); dialog.dismiss(); render(); }).show()));
        preference(appearance, "english", t("Dil: Türkçe", "Language: English"), false);
        preference(appearance, "imperial", t("Imperial birimler", "Imperial units"), false);
        preference(appearance, "animation", t("Animasyonlar", "Animations"), true);
        preference(appearance, "haptic", t("Dokunsal geri bildirim", "Haptic feedback"), true);
        preference(appearance, "reconnect", t("Otomatik yeniden bağlan", "Automatically reconnect"), false);
        appearance.addView(action(t("Adaptör ayarları", "Adapter settings"), this::connectionDialog));
        appearance.addView(label("OBDeep · 1.0", 13, false));
    }

    private void preference(LinearLayout parent, String key, String title, boolean fallback) {
        boolean value = prefs.getBoolean(key, fallback);
        parent.addView(action(title + (value ? " ✓" : ""), () -> { prefs.edit().putBoolean(key, !value).apply(); render(); }));
    }

    private void editVehicle(int index, JSONObject car) {
        LinearLayout form = column(16);
        String[] keys = {"title", "brand", "model", "generation", "year", "engine", "engineCode", "fuel", "transmission", "platform", "redline"};
        String[] hints = {t("Araç adı", "Name"), t("Marka", "Make"), "Model", t("Nesil", "Generation"), t("Yıl", "Year"),
            t("Motor", "Engine"), t("Motor kodu", "Engine code"), t("Yakıt", "Fuel"), t("Şanzıman", "Transmission"),
            t("Platform", "Platform"), t("Kırmızı bölge başlangıcı (rpm)", "Redline (rpm)")};
        List<EditText> edits = new ArrayList<>();
        for (int i = 0; i < keys.length; i++) {
            EditText field = edit(car.optString(keys[i]), hints[i], i == 4 || i == 10);
            edits.add(field);
            form.addView(field);
        }
        ScrollView scroll = new ScrollView(this);
        scroll.addView(form);
        AlertDialog dialog = new AlertDialog.Builder(this).setTitle(t("Araç profili", "Vehicle profile")).setView(scroll)
            .setNegativeButton(android.R.string.cancel, null).setPositiveButton(t("Kaydet", "Save"), null).create();
        dialog.setOnShowListener(d -> dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(view -> {
            if (edits.get(1).getText().toString().trim().isEmpty() || edits.get(2).getText().toString().trim().isEmpty()) {
                edits.get(1).setError(t("Marka ve model gerekli", "Make and model are required"));
                return;
            }
            try {
                for (int i = 0; i < keys.length; i++) car.put(keys[i], edits.get(i).getText().toString().trim());
                if (car.optString("title").isEmpty()) car.put("title", car.optString("brand") + " " + car.optString("model"));
                if (!car.has("id")) car.put("id", java.util.UUID.randomUUID().toString());
                JSONArray array = json("garage");
                if (index < 0) array.put(car); else array.put(index, car);
                endConnection();
                prefs.edit().putString("garage", array.toString()).putString("active", car.optString("id")).apply();
                dialog.dismiss();
                render();
            } catch (JSONException error) {
                edits.get(0).setError(t("Profil kaydedilemedi", "Could not save profile"));
            }
        }));
        dialog.show();
    }

    private void connectionDialog() {
        String[] options = {"Wi-Fi TCP", "Bluetooth Classic", "Bluetooth LE", t("Bağlantıyı kes", "Disconnect")};
        new AlertDialog.Builder(this).setTitle(t("OBD-II adaptörü", "OBD-II adapter"))
            .setItems(options, (dialog, which) -> {
                if (which == 0) wifiDialog();
                else if (which == 1) selectClassic();
                else if (which == 2) selectBle();
                else { endConnection(); render(); }
            }).show();
    }

    private void wifiDialog() {
        LinearLayout form = column(16);
        EditText host = edit(prefs.getString("host", "192.168.0.10"), t("IP adresi", "IP address"), false);
        EditText port = edit(prefs.getString("port", "35000"), "Port", true);
        form.addView(host);
        form.addView(port);
        AlertDialog dialog = new AlertDialog.Builder(this).setTitle("Wi-Fi TCP").setView(form)
            .setNegativeButton(android.R.string.cancel, null).setPositiveButton(t("Bağlan", "Connect"), null).create();
        dialog.setOnShowListener(d -> dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(view -> {
            String address = host.getText().toString().trim();
            int number;
            try { number = Integer.parseInt(port.getText().toString()); }
            catch (NumberFormatException error) { number = -1; }
            if (address.isEmpty() || number <= 0 || number > 65535) { port.setError(t("Adres ve portu denetle", "Check address and port")); return; }
            int selectedPort = number;
            prefs.edit().putString("host", address).putString("port", String.valueOf(number)).apply();
            open(() -> Transport.wifi(address, selectedPort), address + ":" + selectedPort);
            dialog.dismiss();
        }));
        dialog.show();
    }

    private boolean permissions(boolean scan) {
        List<String> needed = new ArrayList<>();
        if (Build.VERSION.SDK_INT >= 31) {
            if (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) needed.add(Manifest.permission.BLUETOOTH_CONNECT);
            if (scan && checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) != PackageManager.PERMISSION_GRANTED) needed.add(Manifest.permission.BLUETOOTH_SCAN);
        } else if (scan && checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            needed.add(Manifest.permission.ACCESS_FINE_LOCATION);
        }
        if (!needed.isEmpty()) { requestPermissions(needed.toArray(new String[0]), scan ? 2 : 1); return false; }
        if (bluetooth != null && bluetooth.isEnabled()) return true;
        notice(t("Bluetooth kapalı veya kullanılamıyor.", "Bluetooth is off or unavailable."));
        return false;
    }

    @Override public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(request, permissions, results);
        if (results.length == 0 || !liveUI) return;
        for (int result : results) if (result != PackageManager.PERMISSION_GRANTED) {
            notice(t("Bluetooth izni verilmedi.", "Bluetooth permission was denied."));
            return;
        }
        if (request == 1) selectClassic(); else if (request == 2) selectBle();
    }

    private void selectClassic() {
        if (!permissions(false)) return;
        List<BluetoothDevice> devices = new ArrayList<>(bluetooth.getBondedDevices());
        if (devices.isEmpty()) { notice(t("Adaptörü Android ayarlarında eşleştir.", "Pair the adapter in Android settings.")); return; }
        String[] names = devices.stream().map(this::deviceName).toArray(String[]::new);
        new AlertDialog.Builder(this).setTitle("Bluetooth Classic").setItems(names, (dialog, which) -> {
            BluetoothDevice device = devices.get(which);
            open(() -> Transport.classic(device), deviceName(device));
        }).show();
    }

    private void selectBle() {
        if (!permissions(true)) return;
        stopBle();
        scanner = bluetooth.getBluetoothLeScanner();
        if (scanner == null) { notice(t("BLE tarayıcısı hazır değil.", "BLE scanner is unavailable.")); return; }
        nearby.clear();
        scanCallback = new ScanCallback() {
            @Override public void onScanResult(int type, ScanResult result) {
                BluetoothDevice device = result.getDevice();
                ui.post(() -> {
                    if (scanCallback == this && nearby.size() < 80) nearby.put(device.getAddress(), device);
                });
            }
        };
        AlertDialog scanningDialog = new AlertDialog.Builder(this).setTitle("Bluetooth LE")
            .setMessage(t("Yakındaki BLE adaptörleri taranıyor…", "Scanning for nearby BLE adapters…"))
            .setNegativeButton(android.R.string.cancel, null).create();
        scanningDialog.setOnDismissListener(d -> stopBle());
        scanningDialog.show();
        scanner.startScan(scanCallback);
        ui.postDelayed(() -> {
            if (!scanningDialog.isShowing()) return;
            scanningDialog.dismiss();
            if (!liveUI) return;
            List<BluetoothDevice> devices = new ArrayList<>(nearby.values());
            if (devices.isEmpty()) { notice(t("BLE cihaz bulunamadı.", "No BLE device found.")); return; }
            new AlertDialog.Builder(this).setTitle("Bluetooth LE")
                .setItems(devices.stream().map(this::deviceName).toArray(String[]::new), (dialog, which) -> {
                    BluetoothDevice device = devices.get(which);
                    open(() -> new Transport.Ble(this, device), deviceName(device));
                }).show();
        }, 4500);
    }

    private void stopBle() {
        if (scanner != null && scanCallback != null) {
            try { scanner.stopScan(scanCallback); } catch (SecurityException ignored) {}
        }
        scanner = null;
        scanCallback = null;
    }

    private String deviceName(BluetoothDevice device) {
        return device.getName() == null ? device.getAddress() : device.getName();
    }

    private void notice(String text) {
        new AlertDialog.Builder(this).setMessage(text).setPositiveButton(android.R.string.ok, null).show();
    }

    private void open(VehicleSession.Factory target, String name) {
        endConnection();
        opening = true;
        adapter = name;
        engine.connect(target, name, prefs.getBoolean("reconnect", false));
        render();
    }

    private void endConnection() {
        engine.disconnect();
        values.clear();
        available.clear();
        points.clear();
        ready = false;
        opening = false;
        scanning = false;
        problem = "";
        diagnostic.clear();
    }

    @Override public void state(boolean connected, String name, String protocolID, String error) {
        ui.post(() -> {
            if (isFinishing() || isDestroyed()) return;
            ready = connected;
            opening = !connected && error == null;
            adapter = name;
            protocol = protocolID;
            problem = error == null ? "" : error;
            render();
        });
    }

    @Override public void live(BitSet ids, Map<Integer, Double> samples, int lag) {
        ui.post(() -> {
            if (isFinishing() || isDestroyed()) return;
            available = ids;
            values = samples;
            latency = lag;
            Double point = samples.get(plotPID);
            if (point != null) {
                points.addLast(point);
                if (points.size() > 120) points.removeFirst();
            }
            if (page == 0) refresh();
        });
    }

    @Override public void scan(int current, List<String> results, boolean done) {
        ui.post(() -> {
            if (isFinishing() || isDestroyed()) return;
            completedSteps = current;
            diagnostic = results;
            scanning = !done && current != 0;
            if (done) archive(results);
            if (page == 1) {
                if (done || current == 0) render();
                else { progress.setProgress(current); diagnosticLines.setText(String.join("\n", results)); }
            }
        });
    }

    private void refresh() {
        connection.setText(ready ? adapter + " · " + protocol + " · " + latency + " ms"
            : opening ? t("Bağlanıyor · ", "Connecting · ") + adapter : problem.isEmpty() ? t("OBD-II bağlantısı yok", "OBD-II disconnected") : problem);
        Double vehicleSpeed = values.get(13);
        speed.value(vehicleSpeed == null ? null : scaled(vehicleSpeed, "km/h"));
        rpm.value(values.get(12));
        Double voltage = values.get(-1);
        readouts.get(-1).setText(voltage == null ? "—" : format(voltage) + " V");
        for (Obd.Sensor sensor : Obd.SENSORS) {
            Double value = values.get(sensor.id());
            String text = value != null ? format(scaled(value, sensor.unit())) + " " + unit(sensor.unit())
                : ready && !available.get(sensor.id()) ? t("Desteklenmiyor", "Unsupported") : "—";
            readouts.get(sensor.id()).setText(text);
        }
        plot.invalidate();
        Obd.Sensor selected = Obd.SENSORS.stream().filter(sensor -> sensor.id() == plotPID).findFirst().orElse(Obd.SENSORS.get(0));
        if (points.isEmpty()) graphStats.setText(t("Ölçüm bekleniyor", "Waiting for readings"));
        else {
            double average = points.stream().mapToDouble(Double::doubleValue).average().orElse(0);
            graphStats.setText(t(selected.tr(), selected.en()) + " · " + unit(selected.unit()) + " · " +
                format(scaled(Collections.min(points), selected.unit())) + " / " + format(scaled(average, selected.unit())) +
                " / " + format(scaled(Collections.max(points), selected.unit())));
        }
    }

    private void choosePlot() {
        String[] names = Obd.SENSORS.stream().map(item -> t(item.tr(), item.en())).toArray(String[]::new);
        new AlertDialog.Builder(this).setTitle(t("Sensör seç", "Choose sensor")).setItems(names, (dialog, index) -> {
            points.clear();
            plotPID = Obd.SENSORS.get(index).id();
            prefs.edit().putInt("chart", plotPID).apply();
            refresh();
        }).show();
    }

    private double scaled(double value, String unit) {
        if (!prefs.getBoolean("imperial", false)) return value;
        return switch (unit) { case "km/h" -> value / 1.609344; case "°C" -> value * 1.8 + 32; case "kPa" -> value / 6.894757; default -> value; };
    }

    private String unit(String unit) {
        if (!prefs.getBoolean("imperial", false)) return unit;
        return switch (unit) { case "km/h" -> "mph"; case "°C" -> "°F"; case "kPa" -> "PSI"; default -> unit; };
    }

    private JSONObject activeVehicle() {
        JSONArray cars = json("garage");
        String id = prefs.getString("active", "");
        for (int i = 0; i < cars.length(); i++) {
            JSONObject row = cars.optJSONObject(i);
            if (row != null && id.equals(row.optString("id"))) return row;
        }
        return new JSONObject();
    }

    private int activeRedline() {
        int rpm = activeVehicle().optInt("redline", 0);
        return rpm >= 1000 && rpm <= 8000 ? rpm : 0;
    }

    private String activeTitle(String fallback) { return activeVehicle().optString("title", fallback); }
    private String historyKey() { return "reports_" + prefs.getString("active", "unassigned"); }

    private JSONArray json(String key) {
        try { return new JSONArray(prefs.getString(key, "[]")); }
        catch (JSONException error) { return new JSONArray(); }
    }

    private void archive(List<String> results) {
        JSONArray newer = new JSONArray(), older = json(historyKey());
        try {
            JSONObject data = new JSONObject().put("date", java.text.DateFormat.getDateTimeInstance().format(new Date()))
                .put("result", String.join("\n", results));
            newer.put(data);
            for (int i = 0; i < Math.min(older.length(), 49); i++) newer.put(older.get(i));
            prefs.edit().putString(historyKey(), newer.toString()).apply();
        } catch (JSONException error) { notice(t("Tarama kaydedilemedi.", "Could not save scan.")); }
    }

    private String format(double number) { return String.format(Locale.getDefault(), "%.1f", number); }

    private LinearLayout card(LinearLayout parent) {
        LinearLayout card = column(14);
        card.setBackground(background(panel));
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
        params.setMargins(0, dp(11), 0, 0);
        parent.addView(card, params);
        return card;
    }

    private GradientDrawable background(int color) {
        GradientDrawable shape = new GradientDrawable();
        shape.setColor(color);
        shape.setCornerRadius(dp(17));
        return shape;
    }

    private LinearLayout column(int padding) {
        LinearLayout line = new LinearLayout(this);
        line.setOrientation(LinearLayout.VERTICAL);
        line.setPadding(dp(padding), dp(padding), dp(padding), dp(padding));
        return line;
    }

    private LinearLayout row() {
        LinearLayout line = new LinearLayout(this);
        line.setGravity(Gravity.CENTER_VERTICAL);
        return line;
    }

    private TextView label(String text, int size, boolean bold) {
        TextView label = new TextView(this);
        label.setText(text);
        label.setTextSize(size);
        label.setTextColor(ink);
        label.setGravity(Gravity.CENTER_VERTICAL);
        if (bold) label.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        return label;
    }

    private TextView action(String title, Runnable callback) {
        TextView button = label(title, 14, true);
        button.setGravity(Gravity.CENTER);
        button.setTextColor(accent);
        button.setPadding(dp(5), dp(9), dp(5), dp(9));
        button.setMinHeight(dp(44));
        button.setFocusable(true);
        button.setOnClickListener(view -> {
            if (prefs.getBoolean("haptic", true)) button.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK);
            callback.run();
        });
        return button;
    }

    private EditText edit(String text, String hint, boolean numeric) {
        EditText field = new EditText(this);
        field.setText(text);
        field.setHint(hint);
        field.setSingleLine(true);
        if (numeric) field.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        return field;
    }

    private final class Plot extends View {
        final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        Plot() { super(MainActivity.this); }
        @Override protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            float y = getHeight();
            paint.setColor(muted);
            paint.setAlpha(42);
            for (int i = 1; i <= 4; i++) canvas.drawLine(0, y * i / 5, getWidth(), y * i / 5, paint);
            if (points.size() < 2) return;
            double minimum = Collections.min(points), maximum = Collections.max(points);
            double range = Math.max(.01, maximum - minimum);
            Path path = new Path();
            int i = 0;
            for (double value : points) {
                float x = i * getWidth() / (float) (points.size() - 1);
                float plotY = (float) (y * (.82 - (value - minimum) * .64 / range));
                if (i == 0) path.moveTo(x, plotY); else path.lineTo(x, plotY);
                i++;
            }
            paint.setColor(accent);
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeWidth(dp(2));
            canvas.drawPath(path, paint);
            paint.setStyle(Paint.Style.FILL);
        }
    }
}
