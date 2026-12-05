<?php
if (!defined('ROOT')) { http_response_code(404); exit; }

/*
 * OBDeep veritabanı şeması (sıfır kurulum).
 * Mevcut kurulumlarda eksik tablo ve sütunları app/setup.php içindeki ensureSchema() tamamlar;
 * bu dosyadaki tablolar oradan "yoksa oluştur" olarak kullanılır. Bütün tablolar aynı karakter setinde
 * (utf8mb4_unicode_ci) olmalı: farklı collation yabancı anahtarları kırar (errno 150).
 * Kodlama işlemleri ve yedeklerinde bilerek yabancı anahtar yok; temizliği Guard::sweep yapar.
 */

return <<<'SQL'
CREATE TABLE users (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  login VARCHAR(120) NOT NULL UNIQUE,
  password_hash VARCHAR(255) NOT NULL,
  status VARCHAR(16) NOT NULL DEFAULT 'active',
  premium_until INT UNSIGNED NOT NULL DEFAULT 0,
  max_devices TINYINT UNSIGNED NOT NULL DEFAULT 2,
  created_at INT UNSIGNED NOT NULL,
  note VARCHAR(255) NULL,
  ban_reason VARCHAR(255) NULL DEFAULT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE devices (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  user_id INT UNSIGNED NOT NULL,
  identifier CHAR(36) NOT NULL,
  name VARCHAR(60) NOT NULL DEFAULT '',
  created_at INT UNSIGNED NOT NULL,
  last_seen INT UNSIGNED NOT NULL,
  revoked TINYINT(1) NOT NULL DEFAULT 0,
  UNIQUE KEY device_per_user (user_id, identifier),
  CONSTRAINT devices_user FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE sessions (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  device_id INT UNSIGNED NOT NULL,
  access_hash BINARY(32) NOT NULL UNIQUE,
  refresh_hash BINARY(32) NOT NULL UNIQUE,
  created_at INT UNSIGNED NOT NULL,
  expires_at INT UNSIGNED NOT NULL,
  refresh_until INT UNSIGNED NOT NULL,
  revoked TINYINT(1) NOT NULL DEFAULT 0,
  KEY sessions_device (device_id),
  CONSTRAINT sessions_device FOREIGN KEY (device_id) REFERENCES devices (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE retired_refresh (
  digest BINARY(32) NOT NULL PRIMARY KEY,
  session_id BIGINT UNSIGNED NOT NULL,
  retired_at INT UNSIGNED NOT NULL,
  CONSTRAINT retired_session FOREIGN KEY (session_id) REFERENCES sessions (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE rate_counts (
  scope VARCHAR(120) NOT NULL,
  bucket INT UNSIGNED NOT NULL,
  count INT UNSIGNED NOT NULL,
  PRIMARY KEY (scope, bucket)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE generations (
  id VARCHAR(80) NOT NULL PRIMARY KEY,
  make VARCHAR(40) NOT NULL,
  model VARCHAR(60) NOT NULL,
  name VARCHAR(120) NOT NULL,
  years VARCHAR(20) NOT NULL DEFAULT '',
  generic TINYINT(1) NOT NULL DEFAULT 0,
  vin_codes VARCHAR(120) NOT NULL DEFAULT ''
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE platforms (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  make VARCHAR(40) NOT NULL,
  series VARCHAR(80) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL,
  UNIQUE KEY platform_series (make, series)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE generation_platforms (
  generation_id VARCHAR(80) NOT NULL,
  platform_id INT UNSIGNED NOT NULL,
  PRIMARY KEY (generation_id, platform_id),
  CONSTRAINT gp_generation FOREIGN KEY (generation_id) REFERENCES generations (id) ON DELETE CASCADE,
  CONSTRAINT gp_platform FOREIGN KEY (platform_id) REFERENCES platforms (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE modules (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  platform_id INT UNSIGNED NOT NULL,
  profile_key VARCHAR(120) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL UNIQUE,
  ecu_module VARCHAR(80) NOT NULL,
  can_address VARCHAR(16) NULL,
  can_response VARCHAR(16) NULL,
  addressing VARCHAR(40) NULL,
  writable TINYINT(1) NOT NULL DEFAULT 0,
  write_blocked_reason VARCHAR(60) NULL,
  login_code VARCHAR(6) NULL,
  feature_count INT UNSIGNED NOT NULL DEFAULT 0,
  categories TEXT NOT NULL,
  payload MEDIUMBLOB NOT NULL,
  payload_sha256 BINARY(32) NOT NULL,
  imported_at INT UNSIGNED NOT NULL,
  KEY modules_platform (platform_id),
  CONSTRAINT modules_platform FOREIGN KEY (platform_id) REFERENCES platforms (id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE module_access (
  user_id INT UNSIGNED NOT NULL,
  day INT UNSIGNED NOT NULL,
  module_id INT UNSIGNED NOT NULL,
  platform_id INT UNSIGNED NOT NULL,
  at INT UNSIGNED NOT NULL,
  PRIMARY KEY (user_id, day, module_id),
  KEY access_platform (user_id, day, platform_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE coding_operations (
  id CHAR(36) NOT NULL PRIMARY KEY,
  session_id BIGINT UNSIGNED NOT NULL,
  user_id INT UNSIGNED NOT NULL,
  module_id INT UNSIGNED NOT NULL,
  feature_id VARCHAR(80) NOT NULL,
  vehicle_hash BINARY(32) NOT NULL,
  client_key BINARY(32) NOT NULL,
  expected_hash BINARY(32) NOT NULL,
  created_at INT UNSIGNED NOT NULL,
  expires_at INT UNSIGNED NOT NULL,
  state VARCHAR(12) NOT NULL,
  is_restore TINYINT(1) NOT NULL DEFAULT 0,
  KEY coding_operations_user (user_id, created_at),
  KEY coding_operations_session (session_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE coding_backups (
  operation_id CHAR(36) NOT NULL PRIMARY KEY,
  encrypted_snapshot BLOB NOT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE api_log (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  at INT UNSIGNED NOT NULL,
  method VARCHAR(8) NOT NULL,
  path VARCHAR(120) NOT NULL,
  status SMALLINT UNSIGNED NOT NULL,
  ms SMALLINT UNSIGNED NOT NULL,
  user_id INT UNSIGNED NULL,
  ip_hash CHAR(24) NOT NULL,
  detail VARCHAR(80) NOT NULL DEFAULT '',
  KEY api_log_at (at),
  KEY api_log_status (status, at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE premium_log (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  user_id INT UNSIGNED NOT NULL,
  admin_id INT UNSIGNED NULL DEFAULT NULL,
  action VARCHAR(20) NOT NULL,
  days INT UNSIGNED NOT NULL DEFAULT 0,
  until_at INT UNSIGNED NOT NULL DEFAULT 0,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_premium_log_user (user_id, id),
  KEY idx_premium_log_time (created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE feature_edits (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  module_id INT UNSIGNED NOT NULL,
  feature_id VARCHAR(80) NOT NULL,
  admin_id INT UNSIGNED NULL DEFAULT NULL,
  field VARCHAR(40) NOT NULL,
  old_value VARCHAR(255) NOT NULL DEFAULT '',
  new_value VARCHAR(255) NOT NULL DEFAULT '',
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_feature_edits_module (module_id, id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE admins (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  username VARCHAR(60) NOT NULL,
  email VARCHAR(190) NULL DEFAULT NULL,
  password VARCHAR(255) NOT NULL,
  role VARCHAR(20) NOT NULL DEFAULT 'admin',
  status VARCHAR(20) NOT NULL DEFAULT 'active',
  totp_secret VARCHAR(255) NULL DEFAULT NULL,
  totp_last_step BIGINT NOT NULL DEFAULT 0,
  totp_recovery TEXT NULL,
  totp_enabled_at DATETIME NULL DEFAULT NULL,
  avatar_url VARCHAR(255) NULL DEFAULT NULL,
  last_login_at DATETIME NULL DEFAULT NULL,
  last_login_ip VARCHAR(45) NULL DEFAULT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  UNIQUE KEY uq_admins_username (username)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE app_config (
  config_key VARCHAR(80) NOT NULL PRIMARY KEY,
  config_value TEXT NOT NULL,
  updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE site_settings (
  setting_key VARCHAR(80) NOT NULL PRIMARY KEY,
  setting_value TEXT NOT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE admin_audit_log (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  admin_id INT UNSIGNED NULL DEFAULT NULL,
  action VARCHAR(80) NOT NULL,
  details TEXT NULL,
  ip VARCHAR(45) NULL DEFAULT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  prev_hash CHAR(64) NULL DEFAULT NULL,
  row_hash CHAR(64) NULL DEFAULT NULL,
  KEY idx_audit_admin (admin_id, id),
  KEY idx_audit_time (created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE admin_logins (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  user_id INT UNSIGNED NULL DEFAULT NULL,
  login VARCHAR(120) NOT NULL DEFAULT '',
  ip VARCHAR(45) NOT NULL,
  user_agent VARCHAR(255) NOT NULL DEFAULT '',
  success TINYINT(1) NOT NULL DEFAULT 0,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_admin_logins_ip (ip, created_at),
  KEY idx_admin_logins_user (user_id, created_at),
  KEY idx_admin_logins_login (login, created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE admin_sessions (
  id CHAR(64) NOT NULL PRIMARY KEY,
  data MEDIUMBLOB NOT NULL,
  user_id INT UNSIGNED NULL DEFAULT NULL,
  ip VARCHAR(45) NULL DEFAULT NULL,
  user_agent VARCHAR(255) NULL DEFAULT NULL,
  remember TINYINT(1) NOT NULL DEFAULT 0,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  last_seen DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_admin_sessions_user (user_id, last_seen),
  KEY idx_admin_sessions_seen (last_seen)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE admin_remember (
  selector CHAR(24) NOT NULL PRIMARY KEY,
  validator_hash CHAR(64) NOT NULL,
  user_id INT UNSIGNED NOT NULL,
  sid_hash CHAR(64) NOT NULL,
  auth_hash CHAR(64) NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  expires_at DATETIME NOT NULL,
  KEY idx_admin_remember_user (user_id),
  KEY idx_admin_remember_exp (expires_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE admin_devices (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  user_id INT UNSIGNED NOT NULL,
  token_hash CHAR(64) NOT NULL,
  label VARCHAR(120) NOT NULL DEFAULT '',
  last_ip VARCHAR(45) NULL DEFAULT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  last_seen_at DATETIME NULL DEFAULT NULL,
  UNIQUE KEY uq_devices_token (token_hash),
  KEY idx_devices_user (user_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE admin_login_approvals (
  token_hash CHAR(64) NOT NULL PRIMARY KEY,
  user_id INT UNSIGNED NOT NULL,
  ip VARCHAR(45) NULL DEFAULT NULL,
  label VARCHAR(120) NOT NULL DEFAULT '',
  remember TINYINT(1) NOT NULL DEFAULT 0,
  status VARCHAR(10) NOT NULL DEFAULT 'pending',
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  decided_at DATETIME NULL DEFAULT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE rate_limits (
  bucket CHAR(64) NOT NULL PRIMARY KEY,
  window_start INT UNSIGNED NOT NULL,
  hits INT UNSIGNED NOT NULL DEFAULT 0,
  KEY idx_rate_window (window_start)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE security_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  severity VARCHAR(10) NOT NULL DEFAULT 'info',
  kind VARCHAR(40) NOT NULL,
  message VARCHAR(500) NOT NULL,
  user_id INT UNSIGNED NULL DEFAULT NULL,
  fingerprint CHAR(40) NULL DEFAULT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  acknowledged_at DATETIME NULL DEFAULT NULL,
  KEY idx_secev_created (created_at),
  KEY idx_secev_fp (fingerprint, created_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE api_metrics (
  bucket DATETIME NOT NULL PRIMARY KEY,
  requests INT UNSIGNED NOT NULL DEFAULT 0,
  client_errors INT UNSIGNED NOT NULL DEFAULT 0,
  server_errors INT UNSIGNED NOT NULL DEFAULT 0,
  total_ms BIGINT UNSIGNED NOT NULL DEFAULT 0,
  max_ms INT UNSIGNED NOT NULL DEFAULT 0
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE error_groups (
  sig CHAR(40) NOT NULL PRIMARY KEY,
  level VARCHAR(16) NOT NULL,
  message VARCHAR(500) NOT NULL,
  file VARCHAR(255) NOT NULL DEFAULT '',
  line INT UNSIGNED NOT NULL DEFAULT 0,
  occurrences INT UNSIGNED NOT NULL DEFAULT 1,
  first_seen DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  last_seen DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  last_url VARCHAR(255) NOT NULL DEFAULT '',
  last_trace TEXT NULL,
  status VARCHAR(10) NOT NULL DEFAULT 'open',
  resolved_at DATETIME NULL DEFAULT NULL,
  notified_at DATETIME NULL DEFAULT NULL,
  KEY idx_err_status (status, last_seen)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE error_daily (
  day DATE NOT NULL,
  sig CHAR(40) NOT NULL,
  n INT UNSIGNED NOT NULL DEFAULT 0,
  PRIMARY KEY (day, sig)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
SQL;
