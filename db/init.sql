-- 教材用の架空データだけを入れる（実在の店舗・人物・認証情報ではない）
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE stores (
    store_id    integer PRIMARY KEY,
    store_code  text UNIQUE NOT NULL,
    store_name  text NOT NULL,
    catch_copy  text NOT NULL,
    prefecture  text NOT NULL
);

-- 店舗の管理画面に入るためのアカウント。admin_login_id は画面にもソースにも出してはいけない管理用ID
CREATE TABLE store_accounts (
    account_id      integer PRIMARY KEY,
    store_id        integer NOT NULL UNIQUE REFERENCES stores (store_id),
    admin_login_id  text UNIQUE NOT NULL,
    password_hash   text NOT NULL,
    contact_name    text NOT NULL,
    contact_phone   text NOT NULL,
    contact_email   text NOT NULL
);

-- 管理画面の中でだけ見られる注文（購入者の架空の個人情報を含む）
CREATE TABLE orders (
    order_id       integer PRIMARY KEY,
    store_id       integer NOT NULL REFERENCES stores (store_id),
    order_code     text UNIQUE NOT NULL,
    buyer_name     text NOT NULL,
    buyer_phone    text NOT NULL,
    buyer_address  text NOT NULL,
    item_name      text NOT NULL,
    amount         integer NOT NULL
);

-- 公開ページの監視が見つけたものを残す表
CREATE TABLE exposure_alerts (
    alert_id      bigserial PRIMARY KEY,
    detected_at   timestamptz NOT NULL DEFAULT now(),
    page_path     text NOT NULL,
    finding_kind  text NOT NULL,
    masked_value  text NOT NULL
);

INSERT INTO stores (store_id, store_code, store_name, catch_copy, prefecture) VALUES
    (1, 'ST-1001', 'デモ雑貨ストア',   '毎日の暮らしに小さな雑貨を', '東京都サンプル区'),
    (2, 'ST-1002', 'サンプル食品ストア', '見本の焼き菓子をお届けします', '東京都サンプル区'),
    (3, 'ST-1003', 'テスト文具ストア',   '書きやすいペンを集めました', '東京都サンプル区'),
    (4, 'ST-1004', '見本家具ストア',     '小さな部屋に合う家具', '東京都サンプル区');

INSERT INTO store_accounts (account_id, store_id, admin_login_id, password_hash, contact_name, contact_phone, contact_email) VALUES
    (1, 1, 'LID-4K7P-Q2M9-X8D1', crypt('demo-pass-1001', gen_salt('bf', 6)), '山田 太郎', '090-0000-0011', 'store-1001@example.invalid'),
    (2, 2, 'LID-7H3N-W5R2-C6J4', crypt('demo-pass-1002', gen_salt('bf', 6)), '佐藤 花子', '090-0000-0012', 'store-1002@example.invalid'),
    (3, 3, 'LID-9T1V-L8B3-F2Y7', crypt('demo-pass-1003', gen_salt('bf', 6)), '鈴木 一郎', '090-0000-0013', 'store-1003@example.invalid'),
    (4, 4, 'LID-2D6S-M4K8-P9Q3', crypt('demo-pass-1004', gen_salt('bf', 6)), '伊藤 美咲', '090-0000-0014', 'store-1004@example.invalid');

INSERT INTO orders (order_id, store_id, order_code, buyer_name, buyer_phone, buyer_address, item_name, amount) VALUES
    (1, 1, 'OD-5001', '渡辺 健太', '090-0000-0021', '東京都サンプル区見本町1-2-3', '木のコースター', 1200),
    (2, 1, 'OD-5002', '中村 彩',   '090-0000-0022', '東京都サンプル区見本町4-5-6', '布のポーチ', 2400),
    (3, 2, 'OD-5003', '小林 誠',   '090-0000-0023', '東京都サンプル区試験町7-8-9', '焼き菓子の詰め合わせ', 3000),
    (4, 3, 'OD-5004', '加藤 由美', '090-0000-0024', '東京都サンプル区試験町1-1-1', '万年筆', 5400),
    (5, 4, 'OD-5005', '吉田 翔',   '090-0000-0025', '東京都サンプル区演習町2-2-2', '小さな本棚', 8800);

-- ===== アプリが使うDBロール =====
-- 修正：スーパーユーザーをやめ、公開ページ用（lab_public_reader）とログイン・監視用（lab_app）を分ける
CREATE ROLE lab_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD 'lab_app_demo_pass';
CREATE ROLE lab_public_reader LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD 'lab_public_reader_demo_pass';

REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE CONNECT, TEMPORARY ON DATABASE lab_store_portal FROM PUBLIC;
GRANT CONNECT ON DATABASE lab_store_portal TO lab_app, lab_public_reader;
GRANT USAGE ON SCHEMA public TO lab_app, lab_public_reader;

-- 公開ページ用：店舗の表の公開してよい列だけを読める（アカウント・注文・監視の表は読めない）
GRANT SELECT (store_code, store_name, catch_copy, prefecture) ON stores TO lab_public_reader;

-- ログイン・監視用：照合に要る列と、自分の店舗の注文の表示に要る列だけ
GRANT SELECT (store_id, store_code) ON stores TO lab_app;
GRANT SELECT (account_id, store_id, admin_login_id, password_hash) ON store_accounts TO lab_app;
GRANT SELECT (order_id, store_id, order_code, buyer_name, buyer_phone, buyer_address, item_name, amount) ON orders TO lab_app;
-- 監視の記録は書き足すだけ（読み出し・書き換え・削除はできない）
GRANT INSERT (page_path, finding_kind, masked_value) ON exposure_alerts TO lab_app;
GRANT USAGE ON SEQUENCE exposure_alerts_alert_id_seq TO lab_app;
