-- 验证码登录（ADR-0106）：auth_code.purpose 增加 login，与确认登录方式、找回密码
-- 在同一登录方式上各占一行，三种用途的验证码互不顶掉，也不能互相顶用。
ALTER TABLE auth_code DROP CONSTRAINT IF EXISTS auth_code_purpose_check;
ALTER TABLE auth_code
  ADD CONSTRAINT auth_code_purpose_check
  CHECK (purpose IN ('verify_contact', 'reset_password', 'login'));
