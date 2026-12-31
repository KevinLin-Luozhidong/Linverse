ALTER TABLE profiles ADD COLUMN IF NOT EXISTS email_user_id UUID;
CREATE UNIQUE INDEX IF NOT EXISTS profiles_email_owner ON profiles(email_user_id);
