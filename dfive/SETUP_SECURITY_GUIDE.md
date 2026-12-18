# Hướng Dẫn Cài Đặt & Vận Hành Hệ Thống Bảo Mật DFive-Cfx

Tài liệu hướng dẫn từng bước triển khai trọn bộ **Siêu Anti-Cheat đa tầng + Anti-Dump + `dfive-guard` C++ + Console DFive Admin (`localhost:40120`) + Dual Discord Webhook** cho hệ sinh thái **DFive (Dual Fate Roleplay)**.

---

## Mục lục
1. [Kiến trúc tổng thể & Nguyên tắc bảo mật](#1-kiến-trúc-tổng-thể--nguyên-tắc-bảo-mật)
2. [Bước 1 — Tạo cặp khóa ký số `manifest.json` cho GitHub Actions & `Launcher_DFive`](#2-bước-1--tạo-cặp-khóa-ký-số-manifestjson-cho-github-actions--launcher_dfive)
3. [Bước 2 — Chạy Migration SQL trên database `dfive_auth`](#3-bước-2--chạy-migration-sql-trên-database-dfive_auth)
4. [Bước 3 — Thiết lập 2 kênh Discord Webhook (Staff & Ban-Wall)](#4-bước-3--thiết-lập-2-kênh-discord-webhook-staff--ban-wall)
5. [Bước 4 — Cài đặt `dfive_anticheat` & `server-security.cfg` trên FXServer](#5-bước-4--cài-đặt-dfive_anticheat--server-securitycfg-trên-fxserver)
6. [Bước 5 — Tích hợp theo từng Framework (`QBCore` / `ESX Legacy` / `Qbox`)](#6-bước-5--tích-hợp-theo-từng-framework-qbcore--esx-legacy--qbox)
7. [Bước 6 — Kết nối Web DFive Admin (`127.0.0.1:40120`) & giữ khóa Caddy](#7-bước-6--kết-nối-web-dfive-admin-12700140120--giữ-khóa-caddy)
8. [Bước 7 — Quy trình bật chế độ Dev → `Log-only` → Release](#8-bước-7--quy-trình-bật-chế-độ-dev--log-only--release)
9. [Bước 8 — Pipeline Anti-Dump cho script client tùy chọn](#9-bước-8--pipeline-anti-dump-cho-script-client-tùy-chọn)
10. [Checklist kiểm tra & Lệnh quản trị nhanh](#10-checklist-kiểm-tra--lệnh-quản-trị-nhanh)

---

## 1. Kiến trúc tổng thể & Nguyên tắc bảo mật

```text
Người chơi
  │
  ▼
Launcher_DFive (kiểm tra chữ ký + SHA-256 manifest.json, nhận vé dfive_bridge 300s)
  │  khởi chạy thẳng: FiveM.exe +connect <host>:<port>
  ▼
DFive Client (C++ dfive-guard: quét PEB/DLL, chống hook dump, khóa NUI DevTools, gỡ asi-five)
  │  Heartbeat HMAC-SHA256 + vé 300s + Dynamic RAM Loader
  ▼
DFive FXServer + dfive_anticheat (OneSync Filter, Safe Events, Honeypots, Behavior Flag-First)
  ├──► Loopback ONLY: http://127.0.0.1:40120/api/internal/ac/* ──► MySQL dfive_auth & Web DFive Admin
  ├──► Discord Staff Webhook (chi tiết bằng chứng, identifiers, coords, ping, cờ HWID ban-evasion)
  └──► Discord Public Ban-Wall Webhook (đã lọc IP/token, chỉ đăng thông báo răn đe)
```

**Bất biến bắt buộc:**
- `auth.aststudio.online` qua **Caddy** chỉ mở `/api/public/*` về `127.0.0.1:40120`, trả `403 Forbidden` cho mọi đường dẫn khác.
- `Launcher_DFive` (kể cả Admin/Dev Mode) **KHÔNG** chứa khóa admin (`dfive_admin_internal_key`), khóa ký (`DFIVE_MANIFEST_PRIVATE_KEY`), hay Discord Webhook URL.
- **Thân thiện quán net**: Cấm chính theo `account_id` trong `dfive_auth`; trùng HWID chỉ tạo cờ `hwid_evasion` đẩy lên Flag Queue & Staff Discord để admin duyệt, không auto-ban cứng HWID ở lần đầu.

---

## 2. Bước 1 — Tạo cặp khóa ký số `manifest.json` cho GitHub Actions & `Launcher_DFive`

Mục đích: đảm bảo `Launcher_DFive` chỉ chạy đúng bản `DFiveClient.zip` do bạn phát hành, chống tráo file DLL.

1. Tạo cặp khóa RSA-2048 (chạy trên VPS Linux hoặc OpenSSL):
   ```bash
   openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out dfive_manifest_private.pem
   openssl rsa -pubout -in dfive_manifest_private.pem -out dfive_manifest_public.pem
   ```
   *(Cất `dfive_manifest_private.pem` ở nơi an toàn, **TUYỆT ĐỐI KHÔNG** commit lên Git.)*

2. Gắn khóa bí mật vào GitHub Actions:
   - Vào **GitHub → `hakewgming/DFive-Cfx` → Settings → Secrets and variables → Actions → New repository secret**.
   - Name: `DFIVE_MANIFEST_PRIVATE_KEY`
   - Value: dán toàn bộ nội dung file `dfive_manifest_private.pem` (gồm cả dòng `-----BEGIN PRIVATE KEY-----` và `-----END PRIVATE KEY-----`).

3. Nhúng **Public Key** (`dfive_manifest_public.pem`) vào `Launcher_DFive`:
   - Khi tải `manifest.json` từ GitHub Releases, `Launcher_DFive` tách bỏ trường `signature`, nén JSON chuẩn (compact) giống `ConvertTo-Json -Compress`, xác minh chữ ký `RSA-SHA256` bằng `dfive_manifest_public.pem`, rồi mới đối chiếu `sha256` từng file trong `DFiveClient/`.

4. Khi chạy build bản Release trên GitHub Actions (`dfive-release-build.yml`), `scripts/package-dfive-client.ps1` sẽ tự động:
   - Gỡ `asi:five`, `scripthookv`, `adhesive` khỏi `components.json` và xóa `asi-five.dll`, `scripthookv.dll`.
   - Đăng ký `dfive:guard` vào `components.json`.
   - Ký số `manifest.json` và `server-manifest.json`.

---

## 3. Bước 2 — Chạy Migration SQL trên database `dfive_auth`

Chạy trên VPS chứa MySQL/MariaDB của `dfive_auth`:

```bash
mysql -u root -p dfive_auth < dfive/sql/001_dfive_anticheat_schema.sql
```

Kiểm tra các bảng đã được tạo thành công:
```sql
USE dfive_auth;
SHOW TABLES LIKE 'ac_%';
-- Kết quả mong đợi: ac_bans, ac_flags, ac_logs
SHOW FULL TABLES WHERE Table_type = 'VIEW';
-- Kết quả mong đợi: v_ac_active_bans
```

---

## 4. Bước 3 — Thiết lập 2 kênh Discord Webhook (Staff & Ban-Wall)

Tạo **2 kênh tách biệt** trong Discord server của bạn:

1. **Kênh riêng Admin/Staff** (ví dụ `#ac-staff-logs`, chỉ role Admin/Mod xem được):
   - Vào *Edit Channel → Integrations → Webhooks → New Webhook* → Copy URL.
   - Kênh này nhận đầy đủ: Tên nhân vật, Server ID, `account_id`/`username`, Discord mention `<@id>`, `license`/`steam`/`fivem`, `hwid_hash` + cảnh báo trùng HWID, `category`, `severity` (đổi màu embed), `coords`, `ping`, số lần tái phạm, `timestamp` giờ VN (`UTC+7`), và JSON `evidence`.
2. **Kênh Ban-Wall công khai** (ví dụ `#ban-wall`, mọi người chơi đều xem để răn đe):
   - Tạo Webhook thứ 2 → Copy URL.
   - Chỉ nhận thông báo `KICKED` / `BANNED` đã lọc sạch dữ liệu nhạy cảm (không IP, không token phiên).

> **Lưu ý:** 2 URL này chỉ đặt trong `server-security.cfg` phía server (đã được `.gitignore` chặn), tuyệt đối không đặt trong `client_scripts`, `shared_scripts`, hay `Launcher_DFive`.

---

## 5. Bước 4 — Cài đặt `dfive_anticheat` & `server-security.cfg` trên FXServer

1. **Chép resource vào FXServer:**
   - Copy toàn bộ thư mục `dfive/resources/dfive_anticheat` vào `resources/[security]/dfive_anticheat`.

2. **Tạo file cấu hình bảo mật thực tế:**
   - Copy `dfive/config/server-security.cfg.example` thành `server-security.cfg` đặt cạnh `server.cfg`.
   - Sinh 3 chuỗi khóa ngẫu nhiên mạnh (64 ký tự hex):
     ```bash
     openssl rand -hex 32   # dùng cho dfive_bridge_ticket_secret
     openssl rand -hex 32   # dùng cho dfive_guard_hmac_key
     openssl rand -hex 32   # dùng cho dfive_admin_internal_key
     ```
   - Điền 3 khóa và 2 Discord Webhook URL vào `server-security.cfg`:
     ```cfg
     set dfive_bridge_ticket_secret "<KHÓA_1_TRÙNG_VỚI_DFIVE_BRIDGE>"
     set dfive_guard_hmac_key "<KHÓA_2_TRÙNG_VỚI_DFIVE_CLIENT>"
     set dfive_admin_internal_key "<KHÓA_3_TRÙNG_VỚI_DFIVE_ADMIN_40120>"
     set dfive_ac_staff_webhook "https://discord.com/api/webhooks/..."
     set dfive_ac_public_webhook "https://discord.com/api/webhooks/..."
     ```

3. **Gọi `server-security.cfg` trong `server.cfg`** (đặt **sau** dòng `ensure` của framework):
   ```cfg
   exec server-security.cfg
   ```

4. **Kiểm tra các Convar OneSync quan trọng** đã có sẵn trong `server-security.cfg`:
   - `sv_entityLockdown strict`
   - `sv_filterRequestControl 2` *(có thể tăng lên `4` khi toàn bộ script đã chuẩn server-side)*
   - `sv_enableNetworkedSounds false`
   - `sv_enableNetworkedPhoneExplosions false`
   - `sv_enableNetworkedScriptEntityStates false`
   - `sv_pureLevel 2` *(hạ xuống `1` nếu muốn cho phép mod âm thanh/đồ họa nhẹ)*
   - `sv_scriptHookAllowed 0`
   - `sv_disableClientReplays true`

---

## 6. Bước 5 — Tích hợp theo từng Framework (`QBCore` / `ESX Legacy` / `QBX`)

`dfive_anticheat` mặc định có `set dfive_ac_framework "auto"` và tự nhận diện theo thứ tự `qbx` → `qbcore` → `esx` → `standalone`.

| Framework | Vị trí đặt `exec server-security.cfg` | Tùy chọn ép cứng (nếu cần) | Quyền Admin bypass AC |
| :--- | :--- | :--- | :--- |
| **QBCore** | Sau `ensure qb-core` | `set dfive_ac_framework "qbcore"` | ACE `dfive.ac.bypass` hoặc QBCore `admin`/`god` |
| **ESX Legacy** | Sau `ensure es_extended` | `set dfive_ac_framework "esx"` | ACE `dfive.ac.bypass` hoặc group `admin`/`superadmin`/`owner` |
| **Qbox (QBX)** | Sau `ensure qbx_core` | `set dfive_ac_framework "qbx"` | ACE `dfive.ac.bypass`, `group.admin`, `group.god` |

### Bọc các sự kiện nhạy cảm bằng Safe Events (chống menu hack trigger)
Trong các script cộng/trừ tiền, thêm/xóa item, revive, setjob, garage, jail, admin menu:

- **Phía Server** (thay `RegisterNetEvent` bằng `RegisterSafeEvent`):
  ```lua
  exports.dfive_anticheat:RegisterSafeEvent('dfive_bank:withdraw', {
      maxAmount = 500000,
      amountArgIndex = 1,
      cooldownMs = 3000,
      requireAlive = true,
      -- allowedJobs = { police = true },        -- tùy chọn
      -- fixedCoords = vector3(150.0, -1040.0, 29.0), maxDistance = 8.0, -- tùy chọn
      -- requireAdmin = true                     -- cho sự kiện admin
  }, function(src, amount)
      -- Xử lý logic thật ở đây (đã qua kiểm tra token phiên + cooldown + giới hạn số tiền)
  end)
  ```
- **Phía Client** (thay `TriggerServerEvent` bằng `TriggerSafeServerEvent`):
  ```lua
  exports.dfive_anticheat:TriggerSafeServerEvent('dfive_bank:withdraw', amount)
  ```
- **Trước khi teleport người chơi từ Server** (spawn, vào nhà, lệnh `/tp` của admin):
  ```lua
  exports.dfive_anticheat:AllowServerTeleport(src, 5000) -- miễn kiểm tra teleport 5 giây
  ```

---

## 7. Bước 6 — Kết nối Web DFive Admin (`127.0.0.1:40120`) & giữ khóa Caddy

1. **Giữ nguyên cấu hình Caddy trên `auth.aststudio.online`**:
   - Chỉ cho phép `/api/public/*` đi về `127.0.0.1:40120`.
   - Mọi đường dẫn khác (bao gồm `/api/internal/*` và trang quản trị) trả `403 Forbidden`.
   - Khi bạn muốn mở Web DFive Admin từ xa, hãy dùng SSH tunnel (ví dụ `ssh -L 40120:127.0.0.1:40120 user@vps`) rồi truy cập `http://localhost:40120`.

2. **Cài 3 endpoint nội bộ trên backend DFive Admin (`127.0.0.1:40120`)** theo đúng hợp đồng tại [`dfive/admin/DFIVE_ADMIN_INTEGRATION.md`](admin/DFIVE_ADMIN_INTEGRATION.md):
   - `POST /api/internal/ac/log` — ghi `ac_logs` (+ tạo `ac_flags` khi `queue_flag = true`).
   - `GET /api/internal/ac/bans?account_id=...&hwid_hash=...` — kiểm tra khóa tài khoản & cờ trùng HWID ban-evasion.
   - `POST /api/internal/ac/action` & `GET /api/internal/ac/action?pending=1` — nhận lệnh `Ban`/`Unban`/`Kick`/`Dismiss` từ tab **Anti-Cheat** và đẩy lệnh kick tức thì sang FXServer.
   - Mọi request đều bắt buộc khớp header `X-DFive-Internal-Key` với `dfive_admin_internal_key`.

3. **Truyền vé `dfive_bridge` (300s TTL)**:
   - Khi `dfive_bridge` cấp vé cho `Launcher_DFive`, ký chuỗi `<account_id>.<username>.<issued_unix>.<nonce>` bằng `HMAC-SHA256(dfive_bridge_ticket_secret)` để tạo vé `<payload>.<sig_hex>`.
   - Truyền vé sang sự kiện server `dfive_bridge:getPendingTicket` trong lúc `playerConnecting` (đã có sẵn hook trong `server/bridge_auth.lua`).

---

## 8. Bước 7 — Quy trình bật chế độ Dev → `Log-only` → Release

| Giai đoạn | `dfive_ac_dev_mode` | `dfive_ac_log_only` | Mục đích & Hành vi |
| :--- | :---: | :---: | :--- |
| **1. Test Local (Dev)** | `1` | `1` | Bỏ qua yêu cầu vé 300s & heartbeat C++; chỉ ghi log, không tự kick khi bạn đang code/debug. Nếu cần test `.asi` hoặc NUI DevTools: đóng gói với `-AllowAsiPlugins` và đặt env `DFIVE_DEV_MODE=1`. |
| **2. Mở Server Thật (24–48h đầu)** | `0` | `1` | Bật đầy đủ xác thực vé + quét hành vi + gửi **Flag Queue** & **Staff Discord**, nhưng **chưa auto-kick/ban** để bạn tinh chỉnh ngưỡng tránh nhận nhầm do lag/script riêng. |
| **3. Vận hành chính thức (Release)** | `0` | `0` | Khóa chặt toàn diện: tự kick/ban các lỗi chắc chắn 100% (honeypot, sai vé, spawn cấm, tiêm DLL/hook) và đẩy tín hiệu nhiễu vào Flag Queue. |

**Đổi nóng chế độ `Log-only` ngay trên console FXServer (không cần restart):**
```text
dfive_ac_logonly 1   # bật chế độ chỉ ghi log
dfive_ac_logonly 0   # bật chế độ xử lý thật (Release)
```

---

## 9. Bước 8 — Pipeline Anti-Dump cho script client tùy chọn

1. **Dynamic In-Memory Loader (đã chạy sẵn)**:
   - Mọi file liệt kê trong `DFiveAC.Config.AntiDump.ProtectedClientModules` (mặc định `protected_client/integrity.lua`) **không khai báo** trong `client_scripts`/`files`, được mã hóa theo khóa phiên từng người chơi và nạp thẳng trong RAM.
2. **Kiểm toán rò rỉ `fxmanifest.lua` tự động**:
   - Khi server khởi động (hoặc gõ `dfive_ac_audit` trên console), `antidump_auditor.lua` tự quét toàn bộ resource và cảnh báo ngay nếu có resource nào lỡ đưa webhook, secret, file `.sql` hoặc file `server/` vào `client_scripts`/`shared_scripts`/`files`.
3. **Obfuscate tùy chọn cho file client tĩnh** (trên Windows PowerShell 7):
   ```powershell
   pwsh ./dfive/tools/obfuscate-client.ps1 -InputDir ./resources/my_script/client -OutputDir ./dist/my_script_client -StripDebugPrints
   ```
   - File có dòng comment `-- @dfive-no-obfuscate` sẽ được bỏ qua nguyên vẹn.
   - File có vòng lặp mỗi frame `Wait(0)` / `Citizen.Wait(0)` chỉ xóa comment/khoảng trắng để **không tụt FPS**.

---

## 10. Checklist kiểm tra & Lệnh quản trị nhanh

### Checklist trước khi mở server chính thức
- [ ] Repo `hakewgming/DFive-Cfx` trên GitHub đã chuyển sang **Private**.
- [ ] Đã thêm secret `DFIVE_MANIFEST_PRIVATE_KEY` trên GitHub Actions và nhúng Public Key vào `Launcher_DFive`.
- [ ] Đã chạy `001_dfive_anticheat_schema.sql` trên `dfive_auth`.
- [ ] Đã điền 3 khóa bí mật mới + 2 Discord Webhook URL trong `server-security.cfg` (và kiểm tra `git status` không theo dõi file này).
- [ ] Đã chạy `dfive_ac_audit` trên console FXServer → `0 warnings`.
- [ ] Đã thử kết nối bằng FiveM gốc (không qua `Launcher_DFive`) → bị chặn ngay ở `playerConnecting`.
- [ ] Đã chạy `Log-only` 24–48h không có false-positive rồi chuyển `dfive_ac_logonly 0`.

### Lệnh console FXServer có sẵn
- `dfive_ac_logonly [1|0]` — bật/tắt nhanh chế độ chỉ ghi log.
- `dfive_ac_audit` — quét lại toàn bộ `fxmanifest.lua` phát hiện rò rỉ server/secret xuống client.
- `dfive_ac_kick <serverId> [lý do]` — kick người chơi kèm log về DFive Admin & Discord.
- `dfive_ac_ban <serverId> [lý do]` — khóa tài khoản `dfive_auth` kèm mã Ban ID, log Staff & đăng Ban-Wall.
