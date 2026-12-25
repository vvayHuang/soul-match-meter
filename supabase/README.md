# 配對伺服器（Supabase）

App 和網頁版的配對都走 Supabase：A 測完會開一輪，B 輸入序號（或點連結）就鎖住這一輪，B 測完結果直接回到 A。

## 一次性設定

1. **開啟匿名登入**：Supabase 後台 → Authentication → Sign In / Providers → 打開 **Allow anonymous sign-ins** → Save。
2. **建資料表**：後台 → SQL Editor → New query，把 [`migrations/20261221000000_pairings.sql`](migrations/20261221000000_pairings.sql) 整份貼上 → Run。再用同樣方式跑 [`migrations/20261225000000_purge_and_ping.sql`](migrations/20261225000000_purge_and_ping.sql)（定時刪除與保活），最後是 [`migrations/20261225120000_guess_limit.sql`](migrations/20261225120000_guess_limit.sql)（限制亂試序號）。各跑一次。
3. **把網址和金鑰給網頁版**：
   - 在 Supabase 後台 → Project Settings → API（或 API Keys）找到 **Project URL** 和 **anon / publishable key**。不要用 `service_role` / secret key。
   - GitHub repo → Settings → Secrets and variables → Actions → **Variables** 分頁 → New repository variable，新增兩個：
     - `SUPABASE_URL`：Project URL
     - `SUPABASE_ANON_KEY`：anon / publishable key
4. **重新部署**：GitHub → Actions → Deploy privacy policy → Run workflow。之後每次推到 main 都會自動帶上。兩個變數少一個，部署就會失敗，不會發佈不能配對的網頁。

anon key 本來就是給瀏覽器用的公開金鑰，放在網頁裡沒關係：它只能匿名登入、呼叫下面的函式，規則都在資料庫裡。

## 在自己電腦上試

暫時把兩個值填進 `web/js/config.js`，試完改回空的，不要 commit。空的時候其他功能都能用，只是不能配對。

## 裡面有什麼

- `pairings`：一輪一列。狀態 `waiting`（①等 B）→ `answering`（②B 作答中，序號鎖住）→ `done`（③完成）；`cancelled` / `expired`（✕A 結束、或 24 小時沒人完成）。B 中途離開會回到 ①；B 拿走序號 15 分鐘沒測完也會自動放開。
- 一組序號只能用一次。每一列建立 48 小時後刪除：資料庫排程（pg_cron）的 `purge-pairings` 每小時刪一次，沒人在玩也會刪。
- 每個人只讀得到自己是 A 或 B 的那幾列，讀不到熱度資料；所有寫入都只能透過函式：`create_pairing`、`pairing_status`、`cancel_pairing`（A），`join_pairing`、`leave_pairing`、`finish_pairing`（B）。
- `serial_misses`：每個匿名帳號一小時內輸入錯誤的次數。有效序號只有 99,840 組，所以一小時內錯 10 次、或開超過 20 輪，就會暫停（`too_many`），最多一小時後恢復。過期的次數每小時刪一次（`purge-serial-misses`）。
- `push_tokens`：之後 iOS 推播和 Web Push 用，現在還沒用到。
- `sm_ping`：只回傳資料庫時間，給下面的保活用。

## 保活

免費專案一週活動太少會被 Supabase 暫停，暫停後就不能配對。[`keepalive.yml`](../.github/workflows/keepalive.yml) 每 6 小時呼叫一次 `sm_ping`，用的是上面第 3 步的兩個變數。

- 手動跑一次：GitHub → Actions → Keep the pairing server awake → Run workflow。
- 公開的 repo 超過 60 天沒有新 commit，GitHub 會關掉排程；到同一頁按 Enable workflow 打開。
- 收到 Supabase 的暫停警告信時，到後台打開專案，再看這個排程有沒有在跑。

## 測試

```sh
# 資料庫函式（需要一個用完即丟的 PostgreSQL 資料庫）
psql -v ON_ERROR_STOP=1 -d <scratch db> \
  -f tests/supabase/supabase-stub.sql \
  -f supabase/migrations/20261221000000_pairings.sql \
  -f supabase/migrations/20261225120000_guess_limit.sql \
  -f tests/supabase/pairings.test.sql

# 網頁版（部署前也會自動跑，沒過就不發佈）
node --test tests/web/*.test.mjs
```
