-- =============================================================================
-- Multimarket schema (PostgreSQL) — Customer / Merchant / Platform Admin
-- Chạy trên môi trường dev/staging sau khi backup.
-- Điều chỉnh bước "MERCHANT_OWNER_USER_ID" trước khi chạy phần seed OWNER.
-- =============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 1) roles
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS roles (
    role_id     SMALLSERIAL PRIMARY KEY,
    role_code   VARCHAR(32)  NOT NULL UNIQUE,
    display_name VARCHAR(100) NOT NULL
);

INSERT INTO roles (role_id, role_code, display_name) VALUES
    (1, 'PLATFORM_ADMIN', 'Quản trị nền tảng'),
    (2, 'CUSTOMER',       'Khách hàng'),
    (3, 'MERCHANT',       'Cửa hàng / Merchant')
ON CONFLICT (role_id) DO NOTHING;

SELECT setval(pg_get_serial_sequence('roles', 'role_id'), (SELECT COALESCE(MAX(role_id), 1) FROM roles));

-- ---------------------------------------------------------------------------
-- 2) users.role_id → FK roles (chỉ khi chưa có FK)
-- ---------------------------------------------------------------------------
ALTER TABLE users
    DROP CONSTRAINT IF EXISTS fk_users_role;

UPDATE users SET role_id = 2 WHERE role_id IS NULL OR role_id NOT IN (1, 2, 3);

ALTER TABLE users
    ADD CONSTRAINT fk_users_role
        FOREIGN KEY (role_id) REFERENCES roles (role_id);

-- ---------------------------------------------------------------------------
-- 3) merchants
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS merchants (
    merchant_id           BIGSERIAL PRIMARY KEY,
    business_name         VARCHAR(255) NOT NULL,
    phone_number          VARCHAR(20),
    email                 VARCHAR(255),
    address               TEXT,
    description           TEXT,
    logo_url              VARCHAR(500),
    banner_url            VARCHAR(500),
    status                VARCHAR(32)  NOT NULL DEFAULT 'PENDING',
    rejection_reason      TEXT,
    reviewed_by_user_id   BIGINT REFERENCES users (user_id),
    reviewed_at           TIMESTAMPTZ,
    enabled               BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at            TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at            TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT chk_merchants_status CHECK (status IN (
        'PENDING', 'APPROVED', 'REJECTED', 'SUSPENDED'
    ))
);

CREATE INDEX IF NOT EXISTS idx_merchants_status ON merchants (status);

-- ---------------------------------------------------------------------------
-- 4) merchant_users (OWNER / STAFF)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS merchant_users (
    id                BIGSERIAL PRIMARY KEY,
    merchant_id       BIGINT        NOT NULL REFERENCES merchants (merchant_id) ON DELETE CASCADE,
    user_id           BIGINT        NOT NULL REFERENCES users (user_id) ON DELETE CASCADE,
    membership_role   VARCHAR(32)   NOT NULL DEFAULT 'OWNER',
    created_at        TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_merchant_users_merchant_user UNIQUE (merchant_id, user_id),
    CONSTRAINT chk_merchant_users_role CHECK (membership_role IN ('OWNER', 'STAFF'))
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_one_owner_per_merchant
    ON merchant_users (merchant_id)
    WHERE membership_role = 'OWNER';

CREATE INDEX IF NOT EXISTS idx_merchant_users_user ON merchant_users (user_id);

-- ---------------------------------------------------------------------------
-- 5) categories.merchant_id
-- ---------------------------------------------------------------------------
ALTER TABLE categories
    ADD COLUMN IF NOT EXISTS merchant_id BIGINT REFERENCES merchants (merchant_id);

-- ---------------------------------------------------------------------------
-- 6) products.merchant_id
-- ---------------------------------------------------------------------------
ALTER TABLE products
    ADD COLUMN IF NOT EXISTS merchant_id BIGINT REFERENCES merchants (merchant_id);

-- ---------------------------------------------------------------------------
-- 7) orders.merchant_id
-- ---------------------------------------------------------------------------
ALTER TABLE orders
    ADD COLUMN IF NOT EXISTS merchant_id BIGINT REFERENCES merchants (merchant_id);

-- ---------------------------------------------------------------------------
-- 8) conversations.merchant_id
-- ---------------------------------------------------------------------------
ALTER TABLE conversations
    ADD COLUMN IF NOT EXISTS merchant_id BIGINT REFERENCES merchants (merchant_id);

-- ---------------------------------------------------------------------------
-- 9) coupons.merchant_id + thay unique mã
-- ---------------------------------------------------------------------------
ALTER TABLE coupons
    ADD COLUMN IF NOT EXISTS merchant_id BIGINT REFERENCES merchants (merchant_id);

ALTER TABLE coupons DROP CONSTRAINT IF EXISTS coupons_coupon_code_key;
ALTER TABLE coupons DROP CONSTRAINT IF EXISTS uk_coupons_code;
ALTER TABLE coupons DROP CONSTRAINT IF EXISTS coupons_coupon_code_unique;

CREATE UNIQUE INDEX IF NOT EXISTS uq_coupons_platform_code
    ON coupons (coupon_code)
    WHERE merchant_id IS NULL;

CREATE UNIQUE INDEX IF NOT EXISTS uq_coupons_merchant_code
    ON coupons (merchant_id, coupon_code)
    WHERE merchant_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 10) shipping_fee_settings.merchant_id (NULL = nền tảng)
--     Unique index tạo ở cuối file sau khi gộp còn tối đa 1 dòng platform.
-- ---------------------------------------------------------------------------
ALTER TABLE shipping_fee_settings
    ADD COLUMN IF NOT EXISTS merchant_id BIGINT REFERENCES merchants (merchant_id);

-- ---------------------------------------------------------------------------
-- 11) notifications.merchant_id (tuỳ chọn)
-- ---------------------------------------------------------------------------
ALTER TABLE notifications
    ADD COLUMN IF NOT EXISTS merchant_id BIGINT REFERENCES merchants (merchant_id);

-- ---------------------------------------------------------------------------
-- 12) Seed: một cửa hàng mặc định + gán FK cho dữ liệu cũ
--     SỬA user_id bên dưới cho đúng chủ cửa hàng thực tế.
-- ---------------------------------------------------------------------------
INSERT INTO merchants (
    business_name, phone_number, email, address, description,
    status, enabled, reviewed_at
)
SELECT
    COALESCE(NULLIF(TRIM(store_name), ''), 'Cửa hàng mặc định'),
    phone_number,
    email,
    address,
    description,
    'APPROVED',
    COALESCE(enabled, TRUE),
    NOW()
FROM store_settings
WHERE NOT EXISTS (SELECT 1 FROM merchants)
ORDER BY id
LIMIT 1;

-- Nếu không có store_settings (hoặc bảng rỗng), tạo một dòng merchant tối thiểu
INSERT INTO merchants (business_name, status, enabled, reviewed_at)
SELECT 'Cửa hàng mặc định', 'APPROVED', TRUE, NOW()
WHERE NOT EXISTS (SELECT 1 FROM merchants);

-- ID cửa hàng mặc định (một dòng đầu tiên theo id nhỏ nhất)
DO $$
DECLARE
    v_merchant_id BIGINT;
BEGIN
    SELECT MIN(merchant_id) INTO v_merchant_id FROM merchants;

    UPDATE categories SET merchant_id = v_merchant_id WHERE merchant_id IS NULL;
    UPDATE products   SET merchant_id = v_merchant_id WHERE merchant_id IS NULL;
    UPDATE orders     SET merchant_id = v_merchant_id WHERE merchant_id IS NULL;
    UPDATE conversations SET merchant_id = v_merchant_id WHERE merchant_id IS NULL;
    -- coupons: giữ nguyên merchant_id NULL = coupon nền tảng

    -- Chỉ giữ một bản ghi shipping nền tảng (merchant_id NULL), xóa các dòng thừa cùng NULL
    DELETE FROM shipping_fee_settings s
    WHERE s.merchant_id IS NULL
      AND s.id > (SELECT MIN(id) FROM shipping_fee_settings s2 WHERE s2.merchant_id IS NULL);
END $$;

-- NOT NULL sau khi backfill (chỉ khi không còn NULL)
ALTER TABLE categories ALTER COLUMN merchant_id SET NOT NULL;
ALTER TABLE products   ALTER COLUMN merchant_id SET NOT NULL;
ALTER TABLE orders     ALTER COLUMN merchant_id SET NOT NULL;
ALTER TABLE conversations ALTER COLUMN merchant_id SET NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS uq_shipping_platform_singleton
    ON shipping_fee_settings (merchant_id)
    WHERE merchant_id IS NULL;

CREATE UNIQUE INDEX IF NOT EXISTS uq_shipping_per_merchant
    ON shipping_fee_settings (merchant_id)
    WHERE merchant_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 13) merchant_users: OWNER — BẮT BUỘC chỉnh user_id
--     Thay <MERCHANT_OWNER_USER_ID> bằng user_id chủ cửa (hoặc dùng biến psql).
-- ---------------------------------------------------------------------------
-- Ví dụ: đặt user 5 làm OWNER của merchant 1 và đổi role MERCHANT
-- UPDATE users SET role_id = 3 WHERE user_id = 5;
-- INSERT INTO merchant_users (merchant_id, user_id, membership_role)
-- SELECT MIN(merchant_id), 5, 'OWNER' FROM merchants
-- ON CONFLICT DO NOTHING;

COMMENT ON TABLE merchants IS 'Cửa hàng; status PENDING/APPROVED/REJECTED cho luồng duyệt Admin nền tảng.';
COMMENT ON TABLE merchant_users IS 'Liên kết user MERCHANT/STAFF với cửa hàng; đúng một OWNER/merchant.';

COMMIT;
