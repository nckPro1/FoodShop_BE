-- =============================================================================
-- Multimarket schema (MySQL 8.0+) — Customer / Merchant / Platform Admin
-- Khuyến nghị: MySQL 8.0.19+ (DROP INDEX IF EXISTS / DROP FOREIGN KEY IF EXISTS).
-- Charset: InnoDB utf8mb4. Backup DB trước khi chạy (script chạy một lần).
-- Cột BIGINT signed để tương thích user_id / order_id kiểu Hibernate mặc định.
-- Sau khi chạy: mở comment phần cuối để gán OWNER + role MERCHANT cho chủ cửa.
-- =============================================================================

SET NAMES utf8mb4;
START TRANSACTION;

-- ---------------------------------------------------------------------------
-- 0) Gỡ FK users → roles cũ (nếu có)
-- ---------------------------------------------------------------------------
ALTER TABLE users DROP FOREIGN KEY IF EXISTS fk_users_role;

-- ---------------------------------------------------------------------------
-- 1) roles (PK cố định 1,2,3)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS roles (
    role_id      TINYINT UNSIGNED NOT NULL,
    role_code    VARCHAR(32)  NOT NULL,
    display_name VARCHAR(100) NOT NULL,
    PRIMARY KEY (role_id),
    UNIQUE KEY uk_roles_code (role_code)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
COMMENT='PLATFORM_ADMIN(1), CUSTOMER(2), MERCHANT(3)';

INSERT IGNORE INTO roles (role_id, role_code, display_name) VALUES
    (1, 'PLATFORM_ADMIN', 'Quản trị nền tảng'),
    (2, 'CUSTOMER',       'Khách hàng'),
    (3, 'MERCHANT',       'Cửa hàng / Merchant');

-- ---------------------------------------------------------------------------
-- 2) users.role_id → FK roles
-- ---------------------------------------------------------------------------
UPDATE users SET role_id = 2 WHERE role_id IS NULL OR role_id NOT IN (1, 2, 3);

ALTER TABLE users
    ADD CONSTRAINT fk_users_role FOREIGN KEY (role_id) REFERENCES roles (role_id);

-- ---------------------------------------------------------------------------
-- 3) merchants
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS merchants (
    merchant_id         BIGINT NOT NULL AUTO_INCREMENT,
    business_name       VARCHAR(255) NOT NULL,
    phone_number        VARCHAR(20) NULL,
    email               VARCHAR(255) NULL,
    address             TEXT NULL,
    description         TEXT NULL,
    logo_url            VARCHAR(500) NULL,
    banner_url          VARCHAR(500) NULL,
    status              VARCHAR(32)  NOT NULL DEFAULT 'PENDING',
    rejection_reason    TEXT NULL,
    reviewed_by_user_id BIGINT NULL,
    reviewed_at         DATETIME(6) NULL,
    enabled             TINYINT(1) NOT NULL DEFAULT 1,
    created_at          DATETIME(6) NOT NULL DEFAULT (UTC_TIMESTAMP(6)),
    updated_at          DATETIME(6) NOT NULL DEFAULT (UTC_TIMESTAMP(6)) ON UPDATE UTC_TIMESTAMP(6),
    PRIMARY KEY (merchant_id),
    CONSTRAINT fk_merchants_reviewed_by FOREIGN KEY (reviewed_by_user_id) REFERENCES users (user_id),
    CONSTRAINT chk_merchants_status CHECK (status IN ('PENDING','APPROVED','REJECTED','SUSPENDED'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
COMMENT='Cửa hàng; luồng duyệt Admin nền tảng';

CREATE INDEX idx_merchants_status ON merchants (status);

-- ---------------------------------------------------------------------------
-- 4) merchant_users + trigger: tối đa một OWNER / merchant
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS merchant_users (
    id               BIGINT NOT NULL AUTO_INCREMENT,
    merchant_id      BIGINT NOT NULL,
    user_id          BIGINT NOT NULL,
    membership_role  VARCHAR(32) NOT NULL DEFAULT 'OWNER',
    created_at       DATETIME(6) NOT NULL DEFAULT (UTC_TIMESTAMP(6)),
    PRIMARY KEY (id),
    UNIQUE KEY uq_merchant_users_merchant_user (merchant_id, user_id),
    CONSTRAINT fk_mu_merchant FOREIGN KEY (merchant_id) REFERENCES merchants (merchant_id) ON DELETE CASCADE,
    CONSTRAINT fk_mu_user FOREIGN KEY (user_id) REFERENCES users (user_id) ON DELETE CASCADE,
    CONSTRAINT chk_mu_role CHECK (membership_role IN ('OWNER','STAFF'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE INDEX idx_merchant_users_user ON merchant_users (user_id);

DROP TRIGGER IF EXISTS trg_merchant_users_bi_one_owner;
DROP TRIGGER IF EXISTS trg_merchant_users_bu_one_owner;

DELIMITER //
CREATE TRIGGER trg_merchant_users_bi_one_owner
BEFORE INSERT ON merchant_users
FOR EACH ROW
BEGIN
    IF NEW.membership_role = 'OWNER' THEN
        IF EXISTS (
            SELECT 1 FROM merchant_users
            WHERE merchant_id = NEW.merchant_id AND membership_role = 'OWNER'
        ) THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Merchant already has an OWNER';
        END IF;
    END IF;
END//

CREATE TRIGGER trg_merchant_users_bu_one_owner
BEFORE UPDATE ON merchant_users
FOR EACH ROW
BEGIN
    IF NEW.membership_role = 'OWNER' THEN
        IF EXISTS (
            SELECT 1 FROM merchant_users
            WHERE merchant_id = NEW.merchant_id
              AND membership_role = 'OWNER'
              AND id <> OLD.id
        ) THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Merchant already has an OWNER';
        END IF;
    END IF;
END//
DELIMITER ;

-- ---------------------------------------------------------------------------
-- 5)–8) merchant_id (MySQL 8.0.12+: ADD COLUMN IF NOT EXISTS)
-- ---------------------------------------------------------------------------
ALTER TABLE categories     ADD COLUMN IF NOT EXISTS merchant_id BIGINT NULL;
ALTER TABLE products       ADD COLUMN IF NOT EXISTS merchant_id BIGINT NULL;
ALTER TABLE orders         ADD COLUMN IF NOT EXISTS merchant_id BIGINT NULL;
ALTER TABLE conversations  ADD COLUMN IF NOT EXISTS merchant_id BIGINT NULL;

-- ---------------------------------------------------------------------------
-- 9) coupons: merchant_id + cột sinh coupon_tenant (platform = -1)
-- ---------------------------------------------------------------------------
ALTER TABLE coupons DROP FOREIGN KEY IF EXISTS fk_coupons_merchant;

ALTER TABLE coupons ADD COLUMN IF NOT EXISTS merchant_id BIGINT NULL;

ALTER TABLE coupons DROP INDEX IF EXISTS coupon_code;
ALTER TABLE coupons DROP INDEX IF EXISTS uk_coupons_code;
ALTER TABLE coupons DROP INDEX IF EXISTS coupons_coupon_code_unique;

ALTER TABLE coupons DROP INDEX IF EXISTS uq_coupons_tenant_code;
ALTER TABLE coupons
    ADD COLUMN IF NOT EXISTS coupon_tenant BIGINT
    GENERATED ALWAYS AS (IFNULL(merchant_id, -1)) STORED;

CREATE UNIQUE INDEX uq_coupons_tenant_code ON coupons (coupon_tenant, coupon_code);

ALTER TABLE coupons
    ADD CONSTRAINT fk_coupons_merchant FOREIGN KEY (merchant_id) REFERENCES merchants (merchant_id);

-- ---------------------------------------------------------------------------
-- 10) shipping_fee_settings.merchant_id
-- ---------------------------------------------------------------------------
ALTER TABLE shipping_fee_settings ADD COLUMN IF NOT EXISTS merchant_id BIGINT NULL;

-- ---------------------------------------------------------------------------
-- 11) notifications.merchant_id
-- ---------------------------------------------------------------------------
ALTER TABLE notifications DROP FOREIGN KEY IF EXISTS fk_notifications_merchant;

ALTER TABLE notifications ADD COLUMN IF NOT EXISTS merchant_id BIGINT NULL;

ALTER TABLE notifications
    ADD CONSTRAINT fk_notifications_merchant FOREIGN KEY (merchant_id) REFERENCES merchants (merchant_id);

-- ---------------------------------------------------------------------------
-- 12) Seed merchant mặc định + backfill + FK bảng chính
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
    COALESCE(enabled, 1),
    UTC_TIMESTAMP(6)
FROM store_settings
WHERE NOT EXISTS (SELECT 1 FROM merchants)
ORDER BY id
LIMIT 1;

INSERT INTO merchants (business_name, status, enabled, reviewed_at)
SELECT 'Cửa hàng mặc định', 'APPROVED', 1, UTC_TIMESTAMP(6)
WHERE NOT EXISTS (SELECT 1 FROM merchants);

SET @v_merchant_id := (SELECT MIN(merchant_id) FROM merchants);

UPDATE categories SET merchant_id = @v_merchant_id WHERE merchant_id IS NULL;
UPDATE products SET merchant_id = @v_merchant_id WHERE merchant_id IS NULL;
UPDATE orders SET merchant_id = @v_merchant_id WHERE merchant_id IS NULL;
UPDATE conversations SET merchant_id = @v_merchant_id WHERE merchant_id IS NULL;

DELETE s FROM shipping_fee_settings s
WHERE s.merchant_id IS NULL
  AND s.id > (SELECT mid FROM (SELECT MIN(id) AS mid FROM shipping_fee_settings WHERE merchant_id IS NULL) t);

ALTER TABLE categories    MODIFY COLUMN merchant_id BIGINT NOT NULL;
ALTER TABLE products      MODIFY COLUMN merchant_id BIGINT NOT NULL;
ALTER TABLE orders        MODIFY COLUMN merchant_id BIGINT NOT NULL;
ALTER TABLE conversations MODIFY COLUMN merchant_id BIGINT NOT NULL;

ALTER TABLE categories    DROP FOREIGN KEY IF EXISTS fk_categories_merchant;
ALTER TABLE products      DROP FOREIGN KEY IF EXISTS fk_products_merchant;
ALTER TABLE orders        DROP FOREIGN KEY IF EXISTS fk_orders_merchant;
ALTER TABLE conversations DROP FOREIGN KEY IF EXISTS fk_conversations_merchant;

ALTER TABLE categories
    ADD CONSTRAINT fk_categories_merchant FOREIGN KEY (merchant_id) REFERENCES merchants (merchant_id);
ALTER TABLE products
    ADD CONSTRAINT fk_products_merchant FOREIGN KEY (merchant_id) REFERENCES merchants (merchant_id);
ALTER TABLE orders
    ADD CONSTRAINT fk_orders_merchant FOREIGN KEY (merchant_id) REFERENCES merchants (merchant_id);
ALTER TABLE conversations
    ADD CONSTRAINT fk_conversations_merchant FOREIGN KEY (merchant_id) REFERENCES merchants (merchant_id);

-- Một bản ghi ship / tenant (IFNULL(merchant_id,-1) unique)
ALTER TABLE shipping_fee_settings DROP INDEX IF EXISTS uq_shipping_tenant;
ALTER TABLE shipping_fee_settings
    ADD COLUMN IF NOT EXISTS shipping_tenant BIGINT
    GENERATED ALWAYS AS (IFNULL(merchant_id, -1)) STORED;

CREATE UNIQUE INDEX uq_shipping_tenant ON shipping_fee_settings (shipping_tenant);

ALTER TABLE shipping_fee_settings DROP FOREIGN KEY IF EXISTS fk_shipping_merchant;
ALTER TABLE shipping_fee_settings
    ADD CONSTRAINT fk_shipping_merchant FOREIGN KEY (merchant_id) REFERENCES merchants (merchant_id);

-- ---------------------------------------------------------------------------
-- 13) Gán OWNER — mở comment và sửa user_id
-- ---------------------------------------------------------------------------
-- UPDATE users SET role_id = 3 WHERE user_id = 5;
-- INSERT INTO merchant_users (merchant_id, user_id, membership_role)
-- SELECT MIN(merchant_id), 5, 'OWNER' FROM merchants;

COMMIT;
