<?php
if (!defined('ROOT')) { http_response_code(404); exit; }

/*
 * Panel işlemleri. Her form "action" alanıyla buraya gelir; yetki actionAllowed() ile,
 * kritik işlemler stepUpRequired() ile (admin.php) denetlenir. Her işlem denetim günlüğüne yazılır.
 */

function panelAction(array $admin): string|array {
    $action = (string)($_POST['action'] ?? '');
    $isAdmin = $admin['role'] === 'admin';
    if (!actionAllowed((string)$admin['role'], $action)) throw new RuntimeException('Bu işlem için yetkiniz yok.');

    if ($action === 'logout') {
        logAdmin((int)$admin['id'], 'logout');
        q('DELETE FROM admin_sessions WHERE id=?', [hash('sha256', (string)session_id())]);
        panelForgetRemember();
        panelDropSession();
        return 'Oturum kapatıldı.';
    }
    if ($action === 'migration_ack') {
        saveSite('migration_seen_' . (int)$admin['id'], (string)($_POST['id'] ?? ''));
        return ['message' => '', 'silent' => true];
    }
    if ($action === 'team_create') {
        requirePasswordConfirm($admin);
        $username = requiredText('username', 32); $email = strtolower(requiredText('email', 190)); $password = (string)($_POST['password'] ?? ''); $role = (string)($_POST['role'] ?? 'support');
        if (!preg_match('/^[\p{L}\p{N}_.-]{3,32}$/u', $username)) throw new RuntimeException('Kullanıcı adı 3-32 karakter olmalı; boşluk içeremez.');
        if (!filter_var($email, FILTER_VALIDATE_EMAIL) || !isset(NB_ROLES[$role])) throw new RuntimeException('E-posta ya da rol geçersiz.');
        if (!nbPasswordStrong($password)) throw new RuntimeException('Şifre en az 12 karakter olmalı, harf ve rakam içermeli; yaygın şifreler kabul edilmez.');
        if (q('SELECT 1 FROM admins WHERE username=? OR (email IS NOT NULL AND email=?)', [$username, $email])->fetchColumn()) throw new RuntimeException('Bu kullanıcı adı ya da e-posta zaten kullanılıyor.');
        q("INSERT INTO admins(username,email,password,role,status) VALUES(?,?,?,?,'active')", [$username,$email,password_hash($password,PASSWORD_DEFAULT),$role]);
        logAdmin((int)$admin['id'], 'team_create', ['target_id'=>(int)db()->lastInsertId(),'role'=>$role,'username'=>$username]);
        return NB_ROLES[$role] . ' hesabı oluşturuldu: ' . $username . '.';
    }
    if ($action === 'security_save') {
        if (!$isAdmin) throw new RuntimeException('Bu işlem için yönetici yetkisi gerekli.');
        requirePasswordConfirm($admin);
        $chat = trim((string)($_POST['telegram_chat_id'] ?? '')); $token = trim((string)($_POST['telegram_bot_token'] ?? ''));
        if ($chat !== '' && !preg_match('/^-?\\d{4,20}$/', $chat)) throw new RuntimeException('Telegram sohbet kimliği yalnızca rakamlardan oluşur (grup için başında - olabilir).');
        if ($token !== '' && !preg_match('/^\\d{6,12}:[A-Za-z0-9_-]{30,50}$/', $token)) throw new RuntimeException('Telegram bot belirteci biçimi geçersiz.');
        saveSite('telegram_chat_id', $chat);
        if ($token !== '') saveSite('telegram_bot_token', encryptSecret($token));
        saveSite('telegram_alerts', isset($_POST['telegram_alerts']) ? '1' : '0');
        saveSite('backup_enabled', isset($_POST['backup_enabled']) ? '1' : '0');
        $mode = ($_POST['backup_mode'] ?? 'db') === 'full' ? 'full' : 'db';
        if ($mode === 'full' && decryptSecret(site('backup_password')) === '' && (string)($_POST['backup_password'] ?? '') === '') throw new RuntimeException('Tam yedek için önce yedek şifresi belirle (ayar dosyası ve anahtarlar da yedeğe girer).');
        saveSite('backup_mode', $mode);
        $backupPassword = (string)($_POST['backup_password'] ?? '');
        if ($backupPassword !== '') { if (strlen($backupPassword) < 10) throw new RuntimeException('Yedek şifresi en az 10 karakter olmalı.'); saveSite('backup_password', encryptSecret($backupPassword)); }
        if (isset($_POST['backup_password_clear'])) saveSite('backup_password', '');
        $list = implode("\n", array_filter(array_map('trim', preg_split('/[\\s,]+/', (string)($_POST['admin_ip_allowlist'] ?? '')))));
        foreach (array_filter(explode("\n", $list)) as $entry) if (!preg_match('/^[0-9a-fA-F:.]{2,45}\\*?$/', $entry)) throw new RuntimeException('IP listesinde geçersiz satır: ' . $entry);
        if ($list !== '') {
            saveSite('admin_ip_allowlist', $list);
            if (!adminIpAllowed()) { saveSite('admin_ip_allowlist', ''); throw new RuntimeException('Listede kendi IP adresiniz (' . clientIp() . ') yok; kilitlenmemeniz için liste kaydedilmedi.'); }
        } else saveSite('admin_ip_allowlist', '');
        logAdmin((int)$admin['id'], 'security_save'); return 'Güvenlik ve yedek ayarları kaydedildi.';
    }
    if ($action === 'telegram_test') {
        if (!$isAdmin) throw new RuntimeException('Bu işlem için yönetici yetkisi gerekli.');
        [$ok, $error] = telegramSend('✅ OBDeep paneli Telegram bağlantısı çalışıyor. ' . date('d.m.Y H:i'));
        if (!$ok) throw new RuntimeException($error);
        return 'Test mesajı Telegram\'a gönderildi.';
    }
    if ($action === 'hub_key') {
        if (!$isAdmin) throw new RuntimeException('Bu işlem için yönetici yetkisi gerekli.');
        requirePasswordConfirm($admin);
        $dir = ROOT . '/storage/hub';
        if (!is_dir($dir) && !@mkdir($dir, 0750, true)) throw new RuntimeException('storage/hub klasörü oluşturulamadı (yazma izni?).');
        @file_put_contents($dir . '/.htaccess', "Require all denied\n");
        $key = bin2hex(random_bytes(32)) . bin2hex(random_bytes(16));
        $php = "<?php\nif (!defined('HUB_SITE_ROOT') && !defined('ROOT')) { http_response_code(404); exit; }\nreturn " . var_export(['key' => $key, 'created' => date('c')], true) . ";\n";
        if (@file_put_contents($dir . '/key.php', $php, LOCK_EX) === false) throw new RuntimeException('Anahtar yazılamadı.');
        @chmod($dir . '/key.php', 0640);
        @copy(ROOT . '/app/hubagent.php', $dir . '/agent.php');
        logAdmin((int)$admin['id'], 'hub_key');
        if (function_exists('securityAlert')) securityAlert("Kontrol botu anahtarı yenilendi.\nYapan: {$admin['username']}\nIP: " . clientIp());
        return 'Kontrol botu anahtarı oluşturuldu. Aşağıdan kopyalayıp bota ver; eski anahtar artık çalışmaz.';
    }
    if ($action === 'backup_now') {
        if (!$isAdmin) throw new RuntimeException('Bu işlem için yönetici yetkisi gerekli.');
        requirePasswordConfirm($admin);
        $result = sendDatabaseBackup(isset($_POST['full']) ? true : null); logAdmin((int)$admin['id'], 'backup_now', ['mode' => isset($_POST['full']) ? 'full' : site('backup_mode', 'db')]); return $result;
    }
    if ($action === 'session_revoke') {
        $prefix = preg_replace('/[^a-f0-9]/', '', (string)($_POST['session'] ?? ''));
        if (strlen($prefix) < 12) throw new RuntimeException('Oturum bulunamadı.');
        q('DELETE FROM admin_sessions WHERE user_id=? AND id LIKE ?', [(int)$admin['id'], $prefix . '%']);
        panelForgetSessionToken((int)$admin['id'], $prefix);
        logAdmin((int)$admin['id'], 'session_revoke'); return 'Oturum kapatıldı.';
    }
    if ($action === 'sessions_revoke') {
        q('DELETE FROM admin_sessions WHERE user_id=? AND id<>?', [(int)$admin['id'], hash('sha256', (string)session_id())]); panelForgetUserTokens((int)$admin['id'], true);
        logAdmin((int)$admin['id'], 'sessions_revoke'); return 'Bu tarayıcı dışındaki tüm oturumlar kapatıldı.';
    }
    if ($action === 'profile') {
        $old=(string)($_POST['current_password']??''); $new=(string)($_POST['password']??''); $again=(string)($_POST['password_again']??$new);
        if(!password_verify($old,$admin['password'])) throw new RuntimeException('Mevcut şifre yanlış.');
        if(!nbPasswordStrong($new)) throw new RuntimeException('Yeni şifre en az 12 karakter olmalı, harf ve rakam içermeli; yaygın şifreler kabul edilmez.');
        if(!hash_equals($new,$again)) throw new RuntimeException('Yeni şifreler birbirini tutmuyor.');
        if(password_verify($new,$admin['password'])) throw new RuntimeException('Yeni şifre eskisiyle aynı olamaz.');
        q('UPDATE admins SET password=? WHERE id=?',[password_hash($new,PASSWORD_DEFAULT),$admin['id']]);
        
        $fresh=q('SELECT * FROM admins WHERE id=?',[$admin['id']])->fetch(); $_SESSION['auth_hash']=panelSessionHash($fresh);
        q('DELETE FROM admin_sessions WHERE user_id=? AND id<>?', [(int)$admin['id'], hash('sha256', (string)session_id())]); panelForgetUserTokens((int)$admin['id'], true);
        logAdmin((int)$admin['id'],'password_change'); securityAlert("Panel şifresi değiştirildi: {$admin['username']}\nIP: ".clientIp());
        return 'Şifre değiştirildi. Diğer cihazlardaki oturumlar kapatıldı.';
    }
    if ($action === 'totp_begin') {
        if (!empty($admin['totp_enabled_at'])) throw new RuntimeException('İki adımlı giriş zaten açık.');
        $secret = totpNewSecret(); $_SESSION['totp_setup'] = ['secret' => $secret, 'at' => time()];
        return ['message' => 'Uygulamada kodu tarayın, ardından 6 haneli kodu girin.', 'data' => ['secret' => trim(chunk_split($secret, 4, ' ')), 'uri' => totpUri($secret, (string)$admin['username'])], 'silent' => true];
    }
    if ($action === 'totp_enable') {
        $setup = $_SESSION['totp_setup'] ?? null;
        if (!$setup || time() - (int)$setup['at'] > 900) throw new RuntimeException('Kurulum süresi doldu. Baştan başlayın.');
        requirePasswordConfirm($admin);
        $step = totpVerify((string)$setup['secret'], (string)($_POST['code'] ?? ''));
        if ($step === null) throw new RuntimeException('Kod doğru değil. Telefonunuzun saatinin otomatik olduğundan emin olup yeni kodu girin.');
        [$codes, $stored] = totpRecoveryCodes();
        q('UPDATE admins SET totp_secret=?,totp_enabled_at=NOW(),totp_recovery=?,totp_last_step=? WHERE id=?', [encryptSecret((string)$setup['secret']), $stored, $step, $admin['id']]);
        unset($_SESSION['totp_setup']);
        $fresh = q('SELECT * FROM admins WHERE id=?', [$admin['id']])->fetch(); $_SESSION['auth_hash'] = panelSessionHash($fresh);
        logAdmin((int)$admin['id'], 'totp_enable'); securityAlert("İki adımlı giriş açıldı: {$admin['username']}");
        return ['message' => 'İki adımlı giriş açıldı. Kurtarma kodlarını güvenli bir yere kaydedin.', 'data' => ['recovery' => $codes]];
    }
    if ($action === 'totp_regen') {
        if (empty($admin['totp_enabled_at'])) throw new RuntimeException('İki adımlı giriş kapalı.');
        requirePasswordConfirm($admin);
        [$codes, $stored] = totpRecoveryCodes();
        q('UPDATE admins SET totp_recovery=? WHERE id=?', [$stored, $admin['id']]);
        logAdmin((int)$admin['id'], 'totp_regen');
        return ['message' => 'Yeni kurtarma kodları üretildi; eskileri artık geçmez.', 'data' => ['recovery' => $codes]];
    }
    if ($action === 'totp_disable') {
        if (empty($admin['totp_enabled_at'])) throw new RuntimeException('İki adımlı giriş zaten kapalı.');
        requirePasswordConfirm($admin);
        $code = (string)($_POST['code'] ?? '');
        $step = totpVerify(decryptSecret((string)$admin['totp_secret']), $code, (int)$admin['totp_last_step']);
        if ($step === null && !totpUseRecovery($admin, $code)) throw new RuntimeException('Doğrulama kodu ya da kurtarma kodu yanlış.');
        q('UPDATE admins SET totp_secret=NULL,totp_enabled_at=NULL,totp_recovery=NULL,totp_last_step=0 WHERE id=?', [$admin['id']]);
        $fresh = q('SELECT * FROM admins WHERE id=?', [$admin['id']])->fetch(); $_SESSION['auth_hash'] = panelSessionHash($fresh);
        logAdmin((int)$admin['id'], 'totp_disable'); securityAlert("İki adımlı giriş KAPATILDI: {$admin['username']}\nIP: " . clientIp());
        return 'İki adımlı giriş kapatıldı.';
    }

    
    if (in_array($action, ['team_update', 'team_reset_password', 'team_reset_2fa', 'team_kick'], true)) {
        requirePasswordConfirm($admin);
        $id = (int)($_POST['id'] ?? 0);
        $target = q('SELECT * FROM admins WHERE id=?', [$id])->fetch();
        if (!$target) throw new RuntimeException('Ekip hesabı bulunamadı.');
        if ($id === (int)$admin['id']) throw new RuntimeException('Kendi hesabınızı buradan değiştiremezsiniz; Hesabım sayfasını kullanın.');
        if ($action === 'team_update') {
            $role = (string)($_POST['role'] ?? $target['role']); $status = (string)($_POST['status'] ?? $target['status']);
            if (!isset(NB_ROLES[$role]) || !in_array($status, ['active', 'suspended'], true)) throw new RuntimeException('Rol ya da durum geçersiz.');
            if ($target['role'] === 'admin' && ($role !== 'admin' || $status !== 'active') && (int)q("SELECT COUNT(*) FROM admins WHERE role='admin' AND status='active'")->fetchColumn() <= 1) throw new RuntimeException('Son aktif yöneticinin yetkisi alınamaz.');
            q('UPDATE admins SET role=?,status=? WHERE id=?', [$role, $status, $id]);
            if ($status !== 'active') { q('DELETE FROM admin_sessions WHERE user_id=?', [$id]); panelForgetUserTokens((int)$id); }
            logAdmin((int)$admin['id'], 'team_update', ['target_id' => $id, 'role' => $role, 'status' => $status]);
            securityAlert("Ekip yetkisi değişti: {$target['username']} → " . NB_ROLES[$role] . ($status !== 'active' ? ' (kapatıldı)' : '') . "\nYapan: {$admin['username']}");
            return $target['username'] . ' güncellendi.';
        }
        if ($action === 'team_reset_password') {
            $new = (string)($_POST['new_password'] ?? '');
            if (!nbPasswordStrong($new)) throw new RuntimeException('Yeni şifre en az 12 karakter olmalı, harf ve rakam içermeli.');
            q('UPDATE admins SET password=? WHERE id=?', [password_hash($new, PASSWORD_DEFAULT), $id]);
            { q('DELETE FROM admin_sessions WHERE user_id=?', [$id]); panelForgetUserTokens((int)$id); }
            logAdmin((int)$admin['id'], 'team_reset_password', ['target_id' => $id]);
            return $target['username'] . ' için yeni şifre ayarlandı; açık oturumları kapatıldı.';
        }
        if ($action === 'team_reset_2fa') {
            q('UPDATE admins SET totp_secret=NULL,totp_enabled_at=NULL,totp_recovery=NULL,totp_last_step=0 WHERE id=?', [$id]);
            { q('DELETE FROM admin_sessions WHERE user_id=?', [$id]); panelForgetUserTokens((int)$id); }
            logAdmin((int)$admin['id'], 'team_reset_2fa', ['target_id' => $id]);
            securityAlert("İki adımlı giriş sıfırlandı: {$target['username']}\nYapan: {$admin['username']}");
            return $target['username'] . ' için iki adımlı giriş kapatıldı.';
        }
        { q('DELETE FROM admin_sessions WHERE user_id=?', [$id]); panelForgetUserTokens((int)$id); }
        logAdmin((int)$admin['id'], 'team_kick', ['target_id' => $id]);
        return $target['username'] . ' için bütün oturumlar kapatıldı.';
    }
    if ($action === 'security_scan') {
        $r = runExposureScan();
        logAdmin((int)$admin['id'], 'security_scan', ['open' => count($r['open'])]);
        if ($r['error']) throw new RuntimeException($r['error']);
        return $r['open'] ? count($r['open']) . ' yol dışarıya açık! Ayrıntılar listede.' : 'Tarama tamam: gizli dosyaların hepsi dışarıya kapalı.';
    }
    if ($action === 'sec_ack') {
        $id = (int)($_POST['id'] ?? 0);
        if ($id > 0) q('UPDATE security_events SET acknowledged_at=NOW() WHERE id=?', [$id]);
        else q('UPDATE security_events SET acknowledged_at=NOW() WHERE acknowledged_at IS NULL');
        logAdmin((int)$admin['id'], 'sec_ack', ['id' => $id ?: 'all']);
        return $id ? 'Olay incelendi olarak işaretlendi.' : 'Bütün olaylar incelendi olarak işaretlendi.';
    }
    if ($action === 'tg_alerts_save') {
        foreach (['coding', 'errors', 'premium'] as $kind) saveSite('tg_alert_' . $kind, isset($_POST['tg_alert_' . $kind]) ? '1' : '0');
        logAdmin((int)$admin['id'], 'tg_alerts_save');
        return 'Anlık uyarı ayarları kaydedildi.';
    }
    if ($action === 'backup_restore') {
        if (!$isAdmin) throw new RuntimeException('Bu işlem için yönetici yetkisi gerekli.');
        requirePasswordConfirm($admin);
        if (trim((string)($_POST['confirm_text'] ?? '')) !== 'GERİ YÜKLE') throw new RuntimeException('Onay için kutuya büyük harflerle GERİ YÜKLE yazın.');
        $file = $_FILES['backup'] ?? null;
        if (!$file || (int)($file['error'] ?? 1) !== UPLOAD_ERR_OK || !is_uploaded_file((string)$file['tmp_name'])) throw new RuntimeException('Yedek dosyası yüklenemedi (sunucunun dosya boyutu sınırını aşmış olabilir).');
        if ((int)$file['size'] > 200 * 1048576) throw new RuntimeException('Yedek dosyası 200 MB\'tan büyük olamaz.');
        @set_time_limit(600);
        logAdmin((int)$admin['id'], 'backup_restore_start', ['file' => mb_substr((string)$file['name'], 0, 100)]);
        $result = restoreDatabaseBackup((string)$file['tmp_name'], (string)$file['name']);
        try { ensureSchema(true); } catch (Throwable $e) { nbReport($e); }
        try { securityAlert('♻️ Veritabanı yedekten geri yüklendi: ' . $admin['username'] . "\nDosya: " . (string)$file['name'] . "\nÖnceki durumun yedeği sunucuda: " . $result['safety']); } catch (Throwable $e) {}
        return ['message' => 'Yedek geri yüklendi: ' . $result['tables'] . ' tablo, ' . $result['statements'] . ' komut. Önceki durumun yedeği sunucuda saklandı. Oturumun kapanmış olabilir; yeniden giriş yap.', 'data' => null];
    }
    if ($action === 'guard_save') {
        requirePasswordConfirm($admin);
        $req = isset($_POST['staff_require_2fa']);
        if ($req && empty($admin['totp_enabled_at'])) throw new RuntimeException('Önce kendi hesabında iki adımlı girişi aç (Profil sayfası), sonra herkes için zorunlu yap.');
        $days = max(0, min(3650, (int)($_POST['staff_inactive_days'] ?? 90)));
        saveSite('staff_inactive_days', (string)$days);
        saveSite('login_approval', isset($_POST['login_approval']) ? '1' : '0');
        $mode = (string)($_POST['step_up_mode'] ?? 'new'); if (in_array($mode, ['new', 'always', 'off'], true)) saveSite('step_up_mode', $mode);
        saveSite('staff_require_2fa', $req ? '1' : '0');
        logAdmin((int)$admin['id'], 'guard_save', ['inactive' => $days, 'approval' => isset($_POST['login_approval']), '2fa' => $req]);
        return 'Ek koruma ayarları kaydedildi.';
    }
    if ($action === 'device_remove') {
        $did = (int)($_POST['id'] ?? 0);
        $own = $admin['role'] === 'admin' ? q('DELETE FROM admin_devices WHERE id=?', [$did]) : q('DELETE FROM admin_devices WHERE id=? AND user_id=?', [$did, $admin['id']]);
        logAdmin((int)$admin['id'], 'device_remove', ['id' => $did]);
        return $own->rowCount() ? 'Cihaz kaldırıldı. O cihazdan bir sonraki girişte yeniden Telegram onayı istenir.' : 'Cihaz bulunamadı.';
    }
    if ($action === 'errors_resolve_all') {
        $n = q("UPDATE error_groups SET status='resolved',resolved_at=NOW() WHERE status='open'")->rowCount();
        logAdmin((int)$admin['id'], 'errors_resolve_all', ['count' => $n]);
        return $n . ' hata çözüldü işaretlendi.';
    }
    if ($action === 'errors_clear_resolved') {
        $sigs = q("SELECT sig FROM error_groups WHERE status='resolved'")->fetchAll(PDO::FETCH_COLUMN);
        if ($sigs) { $marks = implode(',', array_fill(0, count($sigs), '?')); q("DELETE FROM error_daily WHERE sig IN ($marks)", $sigs); q("DELETE FROM error_groups WHERE sig IN ($marks)", $sigs); }
        logAdmin((int)$admin['id'], 'errors_clear_resolved', ['count' => count($sigs)]);
        return count($sigs) . ' kayıt silindi.';
    }
    if ($action === 'error_test') {
        
        $sig = sha1('Test|' . microtime(true));
        q("INSERT INTO error_groups(sig,level,message,file,line,last_url,last_trace) VALUES(?,'Test',?,?,?,?,?)", [$sig, 'Panelden gönderilen deneme hatası (' . date('H:i:s') . '). Gerçek bir sorun yok; çözüldü işaretleyip silebilirsin.', 'app/panel/actions.php', __LINE__, 'POST /admin', '']);
        q('INSERT INTO error_daily(day,sig,n) VALUES(CURDATE(),?,1) ON DUPLICATE KEY UPDATE n=n+1', [$sig]);
        $sent = telegramConfigured() && site('tg_alert_errors', '1') === '1';
        if ($sent) { q('UPDATE error_groups SET notified_at=NOW() WHERE sig=?', [$sig]); staffAlert('errors', "🐞 Deneme hatası\nPanelden gönderildi; hata uyarıları Telegram'a ulaşıyor.\nPanel > Hatalar"); }
        logAdmin((int)$admin['id'], 'error_test');
        return $sent ? 'Deneme hatası oluşturuldu ve Telegram\'a gönderildi.' : 'Deneme hatası oluşturuldu. Telegram uyarısı kapalı olduğu için mesaj gitmedi.';
    }

    if (in_array($action, ['error_resolve', 'error_mute', 'error_delete'], true)) {
        $sig = (string)($_POST['sig'] ?? '');
        if (!preg_match('/^[a-f0-9]{40}$/', $sig)) throw new RuntimeException('Kayıt bulunamadı.');
        $row = q('SELECT status FROM error_groups WHERE sig=?', [$sig])->fetch();
        if (!$row) throw new RuntimeException('Kayıt bulunamadı.');
        if ($action === 'error_resolve') { q("UPDATE error_groups SET status='resolved',resolved_at=NOW() WHERE sig=?", [$sig]); $msg = 'Çözüldü işaretlendi. Tekrar olursa yeniden açılır ve haber gelir.'; }
        elseif ($action === 'error_mute') { $mute = $row['status'] !== 'muted'; q('UPDATE error_groups SET status=? WHERE sig=?', [$mute ? 'muted' : 'open', $sig]); $msg = $mute ? 'Sessize alındı: sayılmaya devam eder, Telegram\'a haber gitmez.' : 'Sesi açıldı.'; }
        else { q('DELETE FROM error_groups WHERE sig=?', [$sig]); q('DELETE FROM error_daily WHERE sig=?', [$sig]); $msg = 'Hata kaydı silindi.'; }
        logAdmin((int)$admin['id'], $action, ['sig' => substr($sig, 0, 10)]);
        return $msg;
    }

    /* ================= Panelden güncelleme (zip yükle, incele, kur, geri dön) ================= */

    if (in_array($action, ['update_upload', 'update_apply', 'update_discard', 'update_backup', 'update_rollback'], true)) {
        if (!$isAdmin) throw new RuntimeException('Bu işlem için yönetici yetkisi gerekli.');
        updateEngine();
        if ($action === 'update_upload') {
            $file = $_FILES['zip'] ?? null;
            $err = (int)($file['error'] ?? UPLOAD_ERR_NO_FILE);
            if ($err === UPLOAD_ERR_INI_SIZE || $err === UPLOAD_ERR_FORM_SIZE) throw new RuntimeException('Zip, sunucunun yükleme sınırını aşıyor (' . ini_get('upload_max_filesize') . '). Hosting panelinden PHP upload_max_filesize ve post_max_size değerini artır.');
            if (!$file || $err !== UPLOAD_ERR_OK || !is_uploaded_file((string)$file['tmp_name'])) throw new RuntimeException('Zip yüklenemedi, tekrar dene.');
            if ((int)$file['size'] > 200 * 1048576) throw new RuntimeException('Zip 200 MB\'tan büyük olamaz.');
            if (!str_ends_with(strtolower((string)$file['name']), '.zip')) throw new RuntimeException('Yalnızca .zip dosyası yüklenebilir.');
            hubEnsureDir(HUB_DIR . '/incoming');
            hubCleanIncoming();
            if (!empty($_SESSION['update_pending'])) { $oldPath = hubUploadPath((string)$_SESSION['update_pending']); @unlink($oldPath . '.zip'); }
            $id = bin2hex(random_bytes(10));
            $path = hubUploadPath($id) . '.zip';
            if (!move_uploaded_file((string)$file['tmp_name'], $path)) throw new RuntimeException('Zip kaydedilemedi (storage klasörüne yazma izni?).');
            try { $report = hubAnalyze($path); }
            catch (Throwable $e) { @unlink($path); throw new RuntimeException($e->getMessage()); }
            if (!$report['ok']) { @unlink($path); throw new RuntimeException('Bu zip kurulamaz: ' . implode(' ', $report['problems'])); }
            $_SESSION['update_pending'] = $id;
            logAdmin((int)$admin['id'], 'update_upload', ['version' => $report['version'], 'file' => mb_substr((string)$file['name'], 0, 80)]);
            return 'Zip incelendi. Aşağıda ne değişeceğini gör, uygunsa kur.';
        }
        if ($action === 'update_discard') {
            if (!empty($_SESSION['update_pending'])) { @unlink(hubUploadPath((string)$_SESSION['update_pending']) . '.zip'); unset($_SESSION['update_pending']); }
            return 'Yüklenen zip silindi.';
        }
        if ($action === 'update_backup') {
            $b = hubBackupCode('manual');
            logAdmin((int)$admin['id'], 'update_backup', ['version' => $b['version'], 'files' => $b['files']]);
            return 'Kod yedeği alındı: ' . $b['version'] . ' · ' . $b['files'] . ' dosya · ' . round($b['size'] / 1048576, 1) . ' MB.';
        }
        requirePasswordConfirm($admin);
        if ($action === 'update_apply') {
            $id = (string)($_SESSION['update_pending'] ?? '');
            if ($id === '' || !hash_equals($id, (string)($_POST['upload_id'] ?? ''))) throw new RuntimeException('Bu sayfa eski kalmış. Zip\'i yeniden yükle.');
            $path = hubUploadPath($id) . '.zip';
            if (!is_file($path)) { unset($_SESSION['update_pending']); throw new RuntimeException('Yüklenen zip bulunamadı (süresi geçmiş olabilir). Yeniden yükle.'); }
            $result = hubApply($path, ['allow_downgrade' => !empty($_POST['allow_downgrade'])]);
            return updateResultMessage($admin, $result, 'update_apply', $path);
        }
        // update_rollback
        $name = basename((string)($_POST['backup'] ?? ''));
        if (!preg_match('/^[0-9-]+_[0-9.]+_[a-z]*\.zip$/', $name) || !is_file(HUB_DIR . '/backups/' . $name)) throw new RuntimeException('Yedek bulunamadı.');
        hubEnsureDir(HUB_DIR . '/incoming');
        $copy = HUB_DIR . '/incoming/restore-' . bin2hex(random_bytes(4)) . '.zip';
        copy(HUB_DIR . '/backups/' . $name, $copy);
        try { $result = hubApply($copy, ['restore' => true]); } finally { @unlink($copy); }
        return updateResultMessage($admin, $result, 'update_rollback', null);
    }

    /* ================= OBDeep: uygulama hesapları ================= */

    if ($action === 'user_create') {
        $login = mb_strtolower(trim((string)($_POST['login'] ?? '')));
        $password = (string)($_POST['password'] ?? '');
        if (!preg_match('/^[a-z0-9_.@+-]{3,120}$/', $login)) throw new RuntimeException('Kullanıcı adı 3-120 karakter olmalı; harf, rakam ve . _ @ + - kullanılabilir.');
        if (q('SELECT 1 FROM users WHERE login=?', [$login])->fetchColumn()) throw new RuntimeException('Bu kullanıcı adı zaten kullanılıyor.');
        if (!nbPasswordStrong($password) || stripos($password, $login) !== false) throw new RuntimeException('Şifre en az 12 karakter olmalı, harf ve rakam içermeli, kullanıcı adını içermemeli.');
        // Premium: boş = genel ayardaki deneme süresi, "none" = yok, 0 = süresiz, sayı = gün.
        $daysRaw = trim((string)($_POST['days'] ?? ''));
        $days = $daysRaw === '' ? (int)configValue('new_user_premium_days', 0) : ($daysRaw === 'none' ? -1 : (int)$daysRaw);
        if (!in_array($daysRaw, ['', 'none'], true) && (!ctype_digit($daysRaw) || $days > 3650)) throw new RuntimeException('Premium süresi geçersiz.');
        $devices = max(1, min(5, (int)($_POST['max_devices'] ?? (int)configValue('default_max_devices', 2))));
        $note = mb_substr(trim((string)($_POST['note'] ?? '')), 0, 255);
        q('INSERT INTO users(login,password_hash,status,premium_until,max_devices,created_at,note) VALUES(?,?,?,0,?,?,?)', [$login, OBDeep\Auth::hashPassword($password), 'active', $devices, time(), $note !== '' ? $note : null]);
        $uid = (int)db()->lastInsertId();
        if ($days === 0 && $daysRaw === '0') obGrantPremium($uid, 0, (int)$admin['id'], 'grant');
        elseif ($days > 0) obGrantPremium($uid, $days, (int)$admin['id'], $daysRaw === '' ? 'trial' : 'grant');
        logAdmin((int)$admin['id'], 'user_create', ['user_id' => $uid, 'login' => $login, 'days' => $days, 'devices' => $devices]);
        watchRefresh();
        return ['message' => $login . ' hesabı açıldı.', 'redirect' => '/admin?p=player&id=' . $uid];
    }

    if (in_array($action, ['premium_grant', 'premium_revoke', 'user_ban', 'user_unban', 'user_note', 'user_devices', 'user_logout_all', 'user_logout_device', 'user_reset_devices', 'user_password', 'user_delete'], true)) {
        $uid = (int)($_POST['user_id'] ?? 0);
        $u = obFindUser($uid);
        if (!$u) throw new RuntimeException('Kullanıcı bulunamadı.');
        $who = $u['login'] . ' (#' . $uid . ')';
        switch ($action) {
            case 'premium_grant':
                $days = (int)($_POST['days'] ?? 30);
                if ($days < 0 || $days > 3650) throw new RuntimeException('Süre 0 (süresiz) ile 3650 gün arasında olmalı.');
                $until = obGrantPremium($uid, $days, (int)$admin['id'], obIsPremium($u) ? 'extend' : 'grant');
                logAdmin((int)$admin['id'], 'premium_grant', ['user_id' => $uid, 'days' => $days, 'until' => date('Y-m-d', $until)]);
                if ($days >= 365 || $days === 0) staffAlert('premium', "⚡ Premium verildi: {$who}\nSüre: " . ($days ? "$days gün" : 'süresiz') . "\nYapan: {$admin['username']}");
                return $days ? 'Premium ' . (obIsPremium($u) ? 'uzatıldı' : 'açıldı') . ': ' . date('d.m.Y H:i', $until) . ' tarihine kadar.' : 'Süresiz premium açıldı.';
            case 'premium_revoke':
                if (!obIsPremium($u)) throw new RuntimeException('Bu kullanıcının premiumu zaten yok.');
                obRevokePremium($uid, (int)$admin['id']);
                logAdmin((int)$admin['id'], 'premium_revoke', ['user_id' => $uid]);
                return 'Premium kapatıldı. Uygulamada kodlama bir sonraki istekte kapanır.';
            case 'user_ban':
                $reason = mb_substr(trim((string)($_POST['reason'] ?? '')), 0, 255);
                q("UPDATE users SET status='suspended', ban_reason=? WHERE id=?", [$reason !== '' ? $reason : null, $uid]);
                $n = obLogoutAll($uid);
                logAdmin((int)$admin['id'], 'user_ban', ['user_id' => $uid, 'reason' => $reason, 'sessions' => $n]);
                return 'Hesap askıya alındı ve bütün cihazlardan çıkarıldı.';
            case 'user_unban':
                q("UPDATE users SET status='active', ban_reason=NULL WHERE id=?", [$uid]);
                logAdmin((int)$admin['id'], 'user_unban', ['user_id' => $uid]);
                return 'Hesap yeniden aktif.';
            case 'user_note':
                $note = mb_substr(trim((string)($_POST['note'] ?? '')), 0, 255);
                q('UPDATE users SET note=? WHERE id=?', [$note !== '' ? $note : null, $uid]);
                logAdmin((int)$admin['id'], 'user_note', ['user_id' => $uid]);
                return 'Not kaydedildi.';
            case 'user_devices':
                $max = (int)($_POST['max_devices'] ?? 2);
                if ($max < 1 || $max > 5) throw new RuntimeException('Cihaz sınırı 1 ile 5 arasında olmalı.');
                q('UPDATE users SET max_devices=? WHERE id=?', [$max, $uid]);
                logAdmin((int)$admin['id'], 'user_devices', ['user_id' => $uid, 'max' => $max]);
                return "Cihaz sınırı $max olarak kaydedildi.";
            case 'user_logout_device':
                $did = (int)($_POST['device_id'] ?? 0);
                $name = (string)(q('SELECT name FROM devices WHERE id=? AND user_id=?', [$did, $uid])->fetchColumn() ?: 'Cihaz');
                if (!obRevokeDevice($uid, $did)) throw new RuntimeException('Bu cihaz zaten iptal edilmiş.');
                logAdmin((int)$admin['id'], 'user_logout_device', ['user_id' => $uid, 'device_id' => $did]);
                return ($name !== '' ? $name : 'Cihaz') . ' iptal edildi; cihaz sınırından düştü.';
            case 'user_logout_all':
                $n = obLogoutAll($uid);
                logAdmin((int)$admin['id'], 'user_logout_all', ['user_id' => $uid, 'count' => $n]);
                return $n . ' oturum kapatıldı. Kullanıcı yeniden giriş yapınca aynı cihazlar kullanılır.';
            case 'user_reset_devices':
                $n = q('DELETE FROM devices WHERE user_id=?', [$uid])->rowCount();
                logAdmin((int)$admin['id'], 'user_reset_devices', ['user_id' => $uid, 'count' => $n]);
                return $n . ' cihaz silindi; kullanıcı yeni telefonuyla giriş yapabilir.';
            case 'user_password':
                if (!$isAdmin) throw new RuntimeException('Bu işlem için yönetici yetkisi gerekli.');
                $new = (string)($_POST['new_password'] ?? '');
                if (!nbPasswordStrong($new) || stripos($new, (string)$u['login']) !== false) throw new RuntimeException('Yeni şifre en az 12 karakter olmalı, harf ve rakam içermeli, kullanıcı adını içermemeli.');
                q('UPDATE users SET password_hash=? WHERE id=?', [OBDeep\Auth::hashPassword($new), $uid]);
                $n = obLogoutAll($uid);
                logAdmin((int)$admin['id'], 'user_password', ['user_id' => $uid, 'sessions' => $n]);
                return 'Şifre değiştirildi; açık oturumlar kapatıldı.';
            case 'user_delete':
                if (!$isAdmin) throw new RuntimeException('Bu işlem için yönetici yetkisi gerekli.');
                requirePasswordConfirm($admin);
                if (mb_strtolower(trim((string)($_POST['confirm_login'] ?? ''))) !== mb_strtolower((string)$u['login'])) throw new RuntimeException('Onay için kullanıcı adını aynen yaz.');
                db()->beginTransaction();
                try {
                    q('DELETE FROM coding_backups WHERE operation_id IN (SELECT id FROM coding_operations WHERE user_id=?)', [$uid]);
                    q('DELETE FROM coding_operations WHERE user_id=?', [$uid]);
                    q('DELETE FROM module_access WHERE user_id=?', [$uid]);
                    q('DELETE FROM users WHERE id=?', [$uid]);
                    db()->commit();
                } catch (Throwable $e) { db()->rollBack(); throw $e; }
                logAdmin((int)$admin['id'], 'user_delete', ['user_id' => $uid, 'login' => $u['login']]);
                watchRefresh();
                return ['message' => 'Kullanıcı, cihazları ve kodlama kayıtları silindi.', 'redirect' => '/admin?p=users'];
        }
    }

    /* ================= OBDeep: uygulama ayarları ================= */

    if ($action === 'app_save') {
        $section = (string)($_POST['section'] ?? '');
        $changed = [];
        $set = function (string $key, mixed $value) use (&$changed): void {
            if (configValue($key) !== $value) { saveConfigValue($key, $value); $changed[] = $key; }
        };
        if ($section === 'maintenance') {
            $set('maintenance_mode', isset($_POST['maintenance_mode']));
            $set('maintenance_message', mb_substr(trim((string)($_POST['maintenance_message'] ?? '')), 0, 300));
        } elseif ($section === 'coding') {
            $set('coding_enabled', isset($_POST['coding_enabled']));
            $set('allow_unverified_writes', isset($_POST['allow_unverified_writes']));
        } elseif ($section === 'version') {
            $min = trim((string)($_POST['min_app_version'] ?? '1.0'));
            if (!preg_match('/^\d+(\.\d+){0,2}$/', $min)) throw new RuntimeException('Sürüm 1.0 ya da 1.2.3 biçiminde olmalı.');
            $set('min_app_version', $min);
        } elseif ($section === 'accounts') {
            $set('registration_enabled', isset($_POST['registration_enabled']));
            $set('default_max_devices', max(1, min(5, (int)($_POST['default_max_devices'] ?? 2))));
            $set('new_user_premium_days', max(0, min(365, (int)($_POST['new_user_premium_days'] ?? 0))));
            $mail = trim((string)($_POST['support_email'] ?? ''));
            if ($mail !== '' && !filter_var($mail, FILTER_VALIDATE_EMAIL)) throw new RuntimeException('Destek e-postası geçerli değil.');
            $set('support_email', $mail);
        } else throw new RuntimeException('Bilinmeyen bölüm.');
        logAdmin((int)$admin['id'], 'app_save', ['section' => $section, 'changed' => $changed]);
        if ($section === 'maintenance' && in_array('maintenance_mode', $changed, true)) securityAlert((configBool('maintenance_mode') ? '🛠️ Bakım modu AÇILDI' : '✅ Bakım modu kapatıldı') . "\nYapan: {$admin['username']}");
        if ($section === 'coding' && $changed) staffAlert('coding', (configBool('coding_enabled', true) ? '✅ Kodlama açıldı' : '⏸️ Kodlama durduruldu') . "\nYapan: {$admin['username']}");
        return $changed ? 'Kaydedildi. Uygulama bir sonraki istekte yeni ayarları kullanır.' : 'Değişiklik yok.';
    }

    /* ================= OBDeep: kodlama verisi ================= */

    if (in_array($action, ['module_save', 'feature_save', 'platform_link', 'platform_unlink', 'generation_save'], true)) {
        if (!$isAdmin) throw new RuntimeException('Kodlama verisini yalnızca yöneticiler değiştirebilir.');
        if ($action === 'module_save') {
            $m = obModule((int)($_POST['module_id'] ?? 0));
            if (!$m) throw new RuntimeException('Modül bulunamadı.');
            $writable = isset($_POST['writable']);
            if ($writable && obIsSafety((string)$m['ecu_module'])) throw new RuntimeException('Hava yastığı, fren, ESP ve direksiyon modülleri güvenlik nedeniyle salt okunur kalır.');
            $reason = mb_substr(trim((string)($_POST['write_blocked_reason'] ?? '')), 0, 60);
            $login = trim((string)($_POST['login_code'] ?? ''));
            if ($login !== '' && !preg_match('/^\d{1,6}$/', $login)) throw new RuntimeException('Login kodu en fazla 6 haneli bir sayı olmalı (örn. 20103).');
            q('UPDATE modules SET writable=?, write_blocked_reason=?, login_code=? WHERE id=?', [$writable ? 1 : 0, $reason !== '' ? $reason : null, $login !== '' ? $login : null, (int)$m['id']]);
            if ($login !== (string)($m['login_code'] ?? '')) q('INSERT INTO feature_edits(module_id,feature_id,admin_id,field,old_value,new_value) VALUES(?,?,?,?,?,?)', [(int)$m['id'], '*', (int)$admin['id'], 'login_code', (string)($m['login_code'] ?? ''), $login]);
            q('INSERT INTO feature_edits(module_id,feature_id,admin_id,field,old_value,new_value) VALUES(?,?,?,?,?,?)', [(int)$m['id'], '*', (int)$admin['id'], 'writable', (string)$m['writable'], $writable ? '1' : '0']);
            logAdmin((int)$admin['id'], 'module_save', ['module_id' => (int)$m['id'], 'module' => $m['ecu_module'], 'writable' => $writable]);
            return $writable ? 'Modül yazmaya açıldı.' : 'Modül salt okunur yapıldı.';
        }
        if ($action === 'feature_save') {
            $m = obModule((int)($_POST['module_id'] ?? 0));
            if (!$m) throw new RuntimeException('Modül bulunamadı.');
            $fid = (string)($_POST['feature_id'] ?? '');
            $data = obModuleData($m);
            $index = null;
            foreach ($data['features'] ?? [] as $i => $f) if ((string)($f['id'] ?? '') === $fid) { $index = $i; break; }
            if ($index === null) throw new RuntimeException('Özellik bulunamadı (modül bu arada yeniden yüklenmiş olabilir).');
            $f = $data['features'][$index];
            $c = obCondition($f);
            $changes = [];
            $text = function (string $key, int $max) use (&$f, &$changes): void {
                if (!isset($_POST[$key])) return;
                $v = trim((string)$_POST[$key]);
                if ($key === 'label' && $v === '') throw new RuntimeException('Özellik adı boş olamaz.');
                $v = mb_substr($v, 0, $max);
                if ((string)($f[$key] ?? '') !== $v) { $changes[$key] = [(string)($f[$key] ?? ''), $v]; $f[$key] = $v; }
            };
            $text('label', 120); $text('description', 600); $text('category', 40);
            if (isset($_POST['value_kind'])) {
                $kind = (string)$_POST['value_kind'];
                if (!isset(OB_VALUE_KINDS[$kind])) throw new RuntimeException('Değer türü geçersiz.');
                if (($f['value_kind'] ?? '') !== $kind) { $changes['value_kind'] = [(string)($f['value_kind'] ?? ''), $kind]; $f['value_kind'] = $kind; }
            }
            $hexField = function (string $key, int $min, int $max, string $label) use (&$c, &$changes): void {
                if (!isset($_POST[$key])) return;
                $raw = trim((string)$_POST[$key]);
                if ($raw === '' && in_array($key, ['value_on', 'value_off', 'bit_mask'], true)) { if (isset($c[$key])) { $changes[$key] = [(string)$c[$key], '']; unset($c[$key]); } return; }
                $hex = obHex($raw, $min, $max);
                if ($hex === null) throw new RuntimeException($label . ' onaltılık (hex) olmalı, ' . ($min === $max ? $min : $min . '-' . $max) . ' bayt. Örnek: ' . str_repeat('0F', $min));
                if (strtoupper((string)($c[$key] ?? '')) !== $hex) { $changes[$key] = [(string)($c[$key] ?? ''), $hex]; $c[$key] = $hex; }
            };
            $hexField('did', 2, 2, 'Veri tanımlayıcısı (DID)');
            $hexField('bit_mask', 1, 1, 'Bit maskesi');
            $hexField('value_on', 1, 8, 'Açık değeri');
            $hexField('value_off', 1, 8, 'Kapalı değeri');
            if (isset($_POST['byte_index']) && $_POST['byte_index'] !== '') {
                $bi = filter_var($_POST['byte_index'], FILTER_VALIDATE_INT, ['options' => ['min_range' => 0, 'max_range' => 255]]);
                if ($bi === false) throw new RuntimeException('Bayt sırası 0 ile 255 arasında bir sayı olmalı.');
                if ((int)($c['byte_index'] ?? -1) !== $bi) { $changes['byte_index'] = [(string)($c['byte_index'] ?? ''), (string)$bi]; $c['byte_index'] = $bi; }
            }
            if (isset($changes['did'])) {
                $c['command_read'] = '22 ' . substr($c['did'], 0, 2) . ' ' . substr($c['did'], 2, 2);
                $f['command_read'] = $c['command_read'];
            }
            if (!$changes) return 'Değişiklik yok.';
            if ($c !== []) { $f['conditions'] = array_values((array)($f['conditions'] ?? [])); $f['conditions'][0] = $c; }
            // Üst düzeydeki aynı alanlar da (eski profillerde var) koşulla aynı tutulur.
            foreach (['byte_index', 'bit_mask', 'value_on', 'value_off'] as $k) if (array_key_exists($k, $f) || isset($changes[$k])) { if (isset($c[$k])) $f[$k] = $c[$k]; else unset($f[$k]); }
            $data['features'][$index] = $f;
            obModuleSave($m, $data);
            foreach ($changes as $field => [$old, $new]) q('INSERT INTO feature_edits(module_id,feature_id,admin_id,field,old_value,new_value) VALUES(?,?,?,?,?,?)', [(int)$m['id'], mb_substr($fid, 0, 80), (int)$admin['id'], $field, mb_substr($old, 0, 255), mb_substr($new, 0, 255)]);
            logAdmin((int)$admin['id'], 'feature_save', ['module_id' => (int)$m['id'], 'feature' => mb_substr($fid, 0, 60), 'fields' => array_keys($changes)]);
            watchRefresh();
            return count($changes) . ' alan kaydedildi: ' . implode(', ', array_keys($changes)) . '. Uygulama modülü bir sonraki açışta yeni hâliyle alır.';
        }
        if ($action === 'platform_link' || $action === 'platform_unlink') {
            $pid = (int)($_POST['platform_id'] ?? 0);
            $gid = (string)($_POST['generation_id'] ?? '');
            if (!q('SELECT 1 FROM platforms WHERE id=?', [$pid])->fetchColumn() || !q('SELECT 1 FROM generations WHERE id=?', [$gid])->fetchColumn()) throw new RuntimeException('Platform ya da araç modeli bulunamadı.');
            if ($action === 'platform_link') q('INSERT IGNORE INTO generation_platforms(generation_id,platform_id) VALUES(?,?)', [$gid, $pid]);
            else q('DELETE FROM generation_platforms WHERE generation_id=? AND platform_id=?', [$gid, $pid]);
            logAdmin((int)$admin['id'], $action, ['platform_id' => $pid, 'generation' => $gid]);
            return $action === 'platform_link' ? 'Platform araç modeline bağlandı; uygulamada bu modelde görünür.' : 'Bağlantı kaldırıldı.';
        }
        // generation_save
        $gid = (string)($_POST['generation_id'] ?? '');
        $g = q('SELECT * FROM generations WHERE id=?', [$gid])->fetch();
        if (!$g) throw new RuntimeException('Araç modeli bulunamadı.');
        $name = mb_substr(trim((string)($_POST['name'] ?? $g['name'])), 0, 120);
        $years = mb_substr(trim((string)($_POST['years'] ?? $g['years'])), 0, 20);
        $vin = strtoupper(preg_replace('/[^A-Za-z0-9,]/', '', (string)($_POST['vin_codes'] ?? $g['vin_codes'])) ?? '');
        if ($name === '') throw new RuntimeException('Model adı boş olamaz.');
        q('UPDATE generations SET name=?, years=?, vin_codes=? WHERE id=?', [$name, $years, mb_substr($vin, 0, 120), $gid]);
        logAdmin((int)$admin['id'], 'generation_save', ['generation' => $gid]);
        return 'Araç modeli kaydedildi. Uygulamadaki araç listesi bir sonraki sürümde güncellenir; şasi numarası tanıma hemen değişir.';
    }

    /* ================= Sistem: ayar dosyası, cron ================= */

    if ($action === 'config_migrate') {
        if (!$isAdmin) throw new RuntimeException('Bu işlem için yönetici yetkisi gerekli.');
        requirePasswordConfirm($admin);
        $from = (string)obConfigFile();
        if (!str_contains($from, '/private/config/')) throw new RuntimeException('Ayarlar zaten yeni yerinde.');
        $raw = require $from;
        if (!is_array($raw) || empty($raw['keys'])) throw new RuntimeException('Eski ayar dosyası okunamadı.');
        $raw = obConfigNormalize($raw);
        $dir = ROOT . '/config';
        if (!is_dir($dir) && !@mkdir($dir, 0750, true)) throw new RuntimeException('config klasörü oluşturulamadı.');
        $tmp = $dir . '/.migrate-' . bin2hex(random_bytes(6)) . '.tmp';
        $php = "<?php\n// OBDeep sunucu ayarları (2.x'ten taşındı " . date('c') . "). Kimseyle paylaşma; keys bölümü kaybolursa kodlama verisi okunamaz.\nreturn " . var_export($raw, true) . ";\n";
        if (@file_put_contents($tmp, $php, LOCK_EX) === false) throw new RuntimeException('Ayar dosyası yazılamadı (config klasörüne yazma izni?).');
        @chmod($tmp, 0600);
        $check = require $tmp;
        if (!is_array($check) || ($check['keys'] ?? null) !== $raw['keys']) { @unlink($tmp); throw new RuntimeException('Yazılan ayar dosyası doğrulanamadı; hiçbir şey değişmedi.'); }
        if (!@rename($tmp, $dir . '/config.php')) { @unlink($tmp); throw new RuntimeException('Ayar dosyası yerine konamadı.'); }
        logAdmin((int)$admin['id'], 'config_migrate');
        securityAlert("Ayar dosyası config/config.php'ye taşındı.\nYapan: {$admin['username']}");
        return 'Ayarlar config/config.php\'ye taşındı. Bir sonraki istek yeni dosyayı kullanır; doğru çalıştığını gördükten sonra private klasörünü ve locate.php dosyasını silebilirsin.';
    }
    if ($action === 'cron_key_regen') {
        saveSite('cron_key', bin2hex(random_bytes(20)));
        logAdmin((int)$admin['id'], 'cron_key_regen');
        return 'Yeni cron adresi oluşturuldu; hosting panelindeki görevi güncelle.';
    }
    if ($action === 'cron_run') {
        $r = runCron();
        logAdmin((int)$admin['id'], 'cron_run', $r);
        return 'Görevler çalıştırıldı. Süresi dolan premium: ' . (int)$r['expired_premiums'] . '.';
    }


    throw new RuntimeException('Bilinmeyen işlem.');
}


/** Güncelleme motoru (kontrol botuyla ortak hubagent.php). Dosya sahnede saat dilimini değiştirdiği için geri alınır. */
function updateEngine(): void {
    if (function_exists('hubApply')) return;
    $tz = date_default_timezone_get();
    require_once ROOT . '/app/hubagent.php';
    date_default_timezone_set($tz);
}

/** hubApply sonucunu panel mesajına çevirir; başarısızsa hata fırlatır. Başarılı kurulumdan sonra yeni dosya yüklenmez. */
function updateResultMessage(array $admin, array $result, string $action, ?string $zipPath): string {
    $summary = implode(' › ', array_map(fn($s) => $s['label'] . ($s['ok'] ? '' : ' (başarısız)'), $result['steps'] ?? []));
    if (empty($result['ok'])) {
        logAdmin((int)$admin['id'], $action, ['ok' => false, 'error' => mb_substr((string)($result['error'] ?? ''), 0, 200), 'rolled_back' => !empty($result['rolled_back'])]);
        throw new RuntimeException((string)($result['error'] ?? 'Güncelleme tamamlanamadı.') . ($summary !== '' ? ' [' . $summary . ']' : ''));
    }
    if ($zipPath !== null) { @unlink($zipPath); unset($_SESSION['update_pending']); }
    logAdmin((int)$admin['id'], $action, ['ok' => true, 'to' => $result['report']['version'] ?? null, 'seconds' => $result['seconds'] ?? null]);
    $v = (string)($result['report']['version'] ?? '?');
    return ($action === 'update_rollback' ? 'Eski sürüme dönüldü: ' : 'Güncelleme kuruldu: ') . $v . ' (' . ($result['seconds'] ?? '?') . ' sn). ' . (!empty($result['needs_external_check']) ? 'Site kendini test edemedi; sayfayı yenileyip kontrol et. ' : '') . 'Kod yedeği alındı, gerekirse Güncelleme sayfasından geri dönebilirsin.';
}
