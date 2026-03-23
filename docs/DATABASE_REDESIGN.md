# Thiết kế lại cơ sở dữ liệu — mô hình ShopeeFood (Customer / Merchant / Platform Admin)

Tài liệu bám schema hiện có (JPA entities trong `com.example.food.model`) và mở rộng sang **đa cửa hàng**: mỗi Merchant có dữ liệu tách bạch; Platform Admin quản nền tảng và **duyệt** cửa hàng.

**Công nghệ:** **MySQL 8.0+** (InnoDB, `utf8mb4`). Driver runtime: `mysql-connector-j` trong `pom.xml`.

Script tương đương cho PostgreSQL (tham khảo): `docs/sql/multimarket_postgresql.sql`.

---

## 1. Nguyên tắc

| Nguyên tắc | Áp dụng |
|------------|---------|
| Một đơn hàng thuộc **một** cửa hàng | `orders.merchant_id` NOT NULL (giỏ/đơn single-merchant). |
| Sản phẩm & danh mục thuộc một cửa hàng | `categories.merchant_id`, `products.merchant_id` NOT NULL. |
| Coupon | **Platform** (`merchant_id IS NULL`) hoặc **cửa hàng**. Unique mã: cột sinh `coupon_tenant = IFNULL(merchant_id, -1)` + `UNIQUE (coupon_tenant, coupon_code)` (MySQL không có partial unique index như PostgreSQL). |
| Vai trò người dùng | Bảng `roles`; `users.role_id` → FK. |
| Đăng ký & duyệt Merchant | `merchants.status`; chủ cửa qua `merchant_users` (OWNER), tối đa **một** OWNER / merchant (**trigger** MySQL). |

---

## 2. Sơ đồ quan hệ (Mermaid)

```mermaid
erDiagram
  roles ||--o{ users : has
  users ||--o{ merchant_users : "OWNER/STAFF"
  merchants ||--o{ merchant_users : employs
  merchants ||--o{ categories : owns
  merchants ||--o{ products : owns
  merchants ||--o{ orders : receives
  merchants ||--o{ coupons : "optional scope"
  merchants ||--o{ conversations : "store chat"
  categories ||--o{ products : contains
  users ||--o{ orders : places

  roles {
    tinyint role_id PK
    varchar role_code UK
    varchar display_name
  }

  users {
    bigint user_id PK
    varchar email UK
    int role_id FK
    boolean is_active
  }

  merchants {
    bigint merchant_id PK
    varchar business_name
    varchar status
    bigint reviewed_by_user_id FK "nullable"
    datetime reviewed_at
  }

  merchant_users {
    bigint id PK
    bigint merchant_id FK
    bigint user_id FK
    varchar membership_role
  }

  categories {
    bigint category_id PK
    bigint merchant_id FK
  }

  products {
    bigint product_id PK
    bigint merchant_id FK
    bigint category_id FK
  }

  orders {
    bigint order_id PK
    bigint user_id FK
    bigint merchant_id FK
  }
```

---

## 3. Bảng mới

### 3.1 `roles`

| Cột | Kiểu (MySQL) | Ghi chú |
|-----|----------------|---------|
| `role_id` | `TINYINT UNSIGNED` PK | Cố định: `1` Platform Admin, `2` Customer, `3` Merchant |
| `role_code` | `VARCHAR(32)` UK | `PLATFORM_ADMIN`, `CUSTOMER`, `MERCHANT` |
| `display_name` | `VARCHAR(100)` | Hiển thị |

### 3.2 `merchants`

| Cột | Kiểu | Ghi chú |
|-----|------|---------|
| `merchant_id` | `BIGINT` AI PK | |
| `business_name` | `VARCHAR(255)` NOT NULL | |
| `phone_number`, `email`, `address`, `description` | | |
| `logo_url`, `banner_url` | `VARCHAR(500)` | Tuỳ chọn |
| `status` | `VARCHAR(32)` | `PENDING`, `APPROVED`, `REJECTED`, `SUSPENDED` |
| `rejection_reason` | `TEXT` | |
| `reviewed_by_user_id` | `BIGINT` FK → `users` | |
| `reviewed_at` | `DATETIME(6)` | |
| `enabled` | `TINYINT(1)` | |
| `created_at`, `updated_at` | `DATETIME(6)` | |

### 3.3 `merchant_users`

| Cột | Kiểu | Ghi chú |
|-----|------|---------|
| `id` | `BIGINT` AI PK | |
| `merchant_id` | `BIGINT` NOT NULL FK | `ON DELETE CASCADE` |
| `user_id` | `BIGINT` NOT NULL FK | |
| `membership_role` | `VARCHAR(32)` | `OWNER`, `STAFF` |
| `created_at` | `DATETIME(6)` | |

`UNIQUE (merchant_id, user_id)`. Một **OWNER** duy nhất / merchant: enforce bằng **trigger** (`trg_merchant_users_bi_one_owner`, `trg_merchant_users_bu_one_owner`).

---

## 4. Thay đổi bảng hiện có

| Bảng | Thay đổi |
|------|----------|
| `users` | FK `role_id` → `roles(role_id)`. Semantics: `2` = Customer (legacy), `1` = Platform Admin, `3` = Merchant. |
| `categories`, `products`, `orders`, `conversations` | `merchant_id` NOT NULL FK → `merchants`. |
| `coupons` | `merchant_id` NULL = nền tảng; cột sinh `coupon_tenant`; bỏ unique đơn trên `coupon_code` (thay bằng unique kép). |
| `shipping_fee_settings` | `merchant_id` NULL = mặc định nền tảng; cột sinh `shipping_tenant`; unique một dòng / tenant. |
| `notifications` | `merchant_id` NULL. |

**Giai đoạn sau:** có thể bỏ `store_settings` sau khi đã migrate sang `merchants`.

---

## 5. Migrate dữ liệu cũ (single-store)

Giống bản PostgreSQL: tạo `roles`, một merchant `APPROVED`, backfill `merchant_id`, gộp `shipping_fee_settings` còn một dòng platform, gán OWNER thủ công (cuối script).

---

## 6. File SQL

| File | Mục đích |
|------|----------|
| `docs/sql/multimarket_mysql.sql` | **Chính:** DDL + DML cho MySQL 8.0+. |
| `docs/sql/multimarket_postgresql.sql` | Tham khảo / môi trường dùng PostgreSQL. |

---

## 7. Mapping sang code Java (bước sau)

- Entity `Role`, `Merchant`, `MerchantUser`.
- Mở rộng `User` + `UserService` / JWT: `ROLE_PLATFORM_ADMIN`, `ROLE_CUSTOMER`, `ROLE_MERCHANT` và `merchantId` khi cần.
- `spring.datasource` trong `application.properties` chuyển sang JDBC MySQL (`jdbc:mysql://...`).
