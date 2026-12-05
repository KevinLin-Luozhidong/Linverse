-- 账号密码：每个账号可自己设一个密码，换设备时用账号 ID + 密码登录，恢复密钥已废除。
-- 只存 scrypt 哈希（password_hash），绝不存明文；没设密码时为空。
ALTER TABLE profiles ADD COLUMN IF NOT EXISTS password_hash TEXT;
