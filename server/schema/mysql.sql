-- OBDeep coding server, MySQL 5.7+/MariaDB 10.3+. Import once in phpMyAdmin, then run bin/import.php.
SET NAMES utf8mb4;

CREATE TABLE users (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  login VARCHAR(120) NOT NULL UNIQUE,
  password_hash VARCHAR(255) NOT NULL,
  status VARCHAR(16) NOT NULL DEFAULT 'active',
  premium_until INT UNSIGNED NOT NULL DEFAULT 0,
  max_devices TINYINT UNSIGNED NOT NULL DEFAULT 2,
  created_at INT UNSIGNED NOT NULL,
  note VARCHAR(255) NULL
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

CREATE TABLE security_events (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  at INT UNSIGNED NOT NULL,
  severity VARCHAR(8) NOT NULL,
  kind VARCHAR(40) NOT NULL,
  user_id INT UNSIGNED NULL,
  ip_hash CHAR(24) NOT NULL,
  detail VARCHAR(255) NOT NULL DEFAULT '',
  KEY events_at (at)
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

-- Admin panel
CREATE TABLE admins (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  login VARCHAR(60) NOT NULL UNIQUE,
  password_hash VARCHAR(255) NOT NULL,
  role VARCHAR(16) NOT NULL DEFAULT 'viewer',
  totp_secret VARBINARY(128) NOT NULL,
  totp_last_step INT UNSIGNED NOT NULL DEFAULT 0,
  recovery_codes TEXT NOT NULL,
  failed_logins INT UNSIGNED NOT NULL DEFAULT 0,
  locked_until INT UNSIGNED NOT NULL DEFAULT 0,
  created_at INT UNSIGNED NOT NULL,
  last_login INT UNSIGNED NOT NULL DEFAULT 0,
  disabled TINYINT(1) NOT NULL DEFAULT 0
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE admin_sessions (
  id_hash BINARY(32) NOT NULL PRIMARY KEY,
  admin_id INT UNSIGNED NOT NULL,
  csrf CHAR(64) NOT NULL,
  ua_hash CHAR(24) NOT NULL,
  ip_hash CHAR(24) NOT NULL,
  created_at INT UNSIGNED NOT NULL,
  last_seen INT UNSIGNED NOT NULL,
  step_up_until INT UNSIGNED NOT NULL DEFAULT 0,
  pending TINYINT(1) NOT NULL DEFAULT 0,
  KEY admin_sessions_admin (admin_id),
  CONSTRAINT admin_sessions_admin FOREIGN KEY (admin_id) REFERENCES admins (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE admin_audit (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  at INT UNSIGNED NOT NULL,
  admin_id INT UNSIGNED NULL,
  action VARCHAR(40) NOT NULL,
  target VARCHAR(120) NOT NULL DEFAULT '',
  detail VARCHAR(255) NOT NULL DEFAULT '',
  ip_hash CHAR(24) NOT NULL,
  KEY admin_audit_at (at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Coding write operations: one short-lived, one-time ticket per write, with an encrypted before/after backup.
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
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- No foreign keys on these two: shared-hosting MySQL often rejects cross-table FKs (errno 150) on import.
-- Cleanup is done in code (Guard::sweep removes expired operations and their orphaned backups).
CREATE TABLE coding_backups (
  operation_id CHAR(36) NOT NULL PRIMARY KEY,
  encrypted_snapshot BLOB NOT NULL
) ENGINE=InnoDB;

-- Operations: maintenance flag + key/value settings
CREATE TABLE settings (
  name VARCHAR(40) NOT NULL PRIMARY KEY,
  value VARCHAR(255) NOT NULL,
  updated_at INT UNSIGNED NOT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- API request log (errors always; successes sampled). Swept after a few days.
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
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- Backend update history (ZIP uploads, backups, rollbacks)
CREATE TABLE update_history (
  id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  at INT UNSIGNED NOT NULL,
  admin_id INT UNSIGNED NULL,
  version VARCHAR(40) NOT NULL,
  action VARCHAR(16) NOT NULL,
  files SMALLINT UNSIGNED NOT NULL DEFAULT 0,
  sha256 CHAR(64) NOT NULL DEFAULT '',
  backup VARCHAR(80) NOT NULL DEFAULT '',
  result VARCHAR(16) NOT NULL,
  detail VARCHAR(200) NOT NULL DEFAULT ''
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
