-- OBDeep upgrade: new tables for coding write flow + operations. Import once in phpMyAdmin.
SET NAMES utf8mb4;

CREATE TABLE IF NOT EXISTS settings (
  name VARCHAR(40) NOT NULL PRIMARY KEY,
  value VARCHAR(255) NOT NULL,
  updated_at INT UNSIGNED NOT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS api_log (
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

CREATE TABLE IF NOT EXISTS update_history (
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

CREATE TABLE IF NOT EXISTS coding_operations (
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
  CONSTRAINT coding_operations_session FOREIGN KEY (session_id) REFERENCES sessions (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS coding_backups (
  operation_id CHAR(36) NOT NULL PRIMARY KEY,
  encrypted_snapshot BLOB NOT NULL,
  CONSTRAINT coding_backups_op FOREIGN KEY (operation_id) REFERENCES coding_operations (id) ON DELETE CASCADE
) ENGINE=InnoDB;
