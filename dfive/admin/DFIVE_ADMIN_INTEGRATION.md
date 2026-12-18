# Tích hợp Console Anti-Cheat vào Web DFive Admin (`http://localhost:40120`)

> **Bất biến bảo mật mạng (Caddy Reverse Proxy):**
> Domain `auth.aststudio.online` **CHỈ** proxy `/api/public/*` về `127.0.0.1:40120` và trả `403 Forbidden` cho mọi đường dẫn khác.
> Toàn bộ API `/api/internal/ac/*` và giao diện tab **Anti-Cheat** chỉ lắng nghe trên `127.0.0.1:40120` (local/SSH tunnel), **tuyệt đối không mở public**.

---

## 1. Internal Loopback API (`127.0.0.1:40120`)

Mọi request từ `dfive_anticheat` (FXServer) đều gửi kèm header xác thực:
```http
X-DFive-Internal-Key: <dfive_admin_internal_key>
Content-Type: application/json
```
*(Nếu thiếu hoặc sai header → trả `401 Unauthorized`.)*

### 1.1 `POST /api/internal/ac/log`
Nhận sự kiện vi phạm/cảnh báo từ `dfive_anticheat` (`server/admin_api.lua`):
- Ghi 1 dòng vào `dfive_auth.ac_logs`.
- Nếu `queue_flag === true` (mức `FLAGGED`): tự động tạo thêm 1 dòng `status = 'pending'` vào `dfive_auth.ac_flags` liên kết `log_id`.
- Phát sự kiện real-time qua SSE/WebSocket nội bộ lên tab **Live Feed** của DFive Admin.
- **Fallback an toàn**: Nếu `127.0.0.1:40120` tạm dừng, `dfive_anticheat` tự ghi nối tiếp vào `resources/dfive_anticheat/logs/ac_fallback_YYYY-MM-DD.jsonl` (không mất bằng chứng).

### 1.2 `GET /api/internal/ac/bans?account_id=<id>&hwid_hash=<hash>`
Được gọi bởi `dfive_anticheat` trong `playerConnecting` và bởi `dfive_bridge` trước khi cấp vé 300s:
- Tra `v_ac_active_bans` theo `account_id`:
  - Nếu có ban đang hiệu lực → trả `{ "banned": true, "ban_id": "DFB-...", "reason": "...", "expires_at": null }`.
- Nếu `account_id` không bị ban nhưng `hwid_hash` trùng với 1 dòng trong `v_ac_active_bans`:
  - **Không chặn kết nối (thân thiện quán net)**; trả `{ "banned": false, "hwid_evasion": true, "matched_ban_id": "DFB-..." }` để `dfive_anticheat` gắn cờ cảnh báo lên Flag Queue & Staff Discord.

### 1.3 `POST /api/internal/ac/action` & `GET /api/internal/ac/action?pending=1`
- `POST` (từ Web DFive Admin hoặc `dfive_anticheat`): thực thi `ban`, `unban`, `kick`, `dismiss`:
  - `ban`: ghi vào `ac_bans`, đồng bộ trạng thái bị khóa với tab `Accounts` của `dfive_auth`, cập nhật `ac_flags.status = 'banned'`, và xếp lệnh `kick/ban` vào hàng đợi pending để FXServer ngắt kết nối người chơi ngay lập tức nếu đang online.
  - `unban`: cập nhật `ac_bans.is_active = 0`, `unbanned_by`, `unbanned_at`.
  - `dismiss`: cập nhật `ac_flags.status = 'dismissed'`.
- `GET ?pending=1`: FXServer (`server/admin_api.lua`) poll mỗi 4 giây để nhận lệnh `kick`/`ban` tức thì và trả `actions: [...]` (tiêu thụ 1 lần).

---

## 2. Đặc tả giao diện Tab `Anti-Cheat` trên Web DFive Admin (`localhost:40120`)

1. **Live Feed**:
   - Bảng real-time (màu badge theo `severity`: `LOW` xanh, `MEDIUM` cam, `HIGH` đỏ, `CRITICAL` đỏ đậm).
   - Lọc nhanh theo `category` (`BRIDGE_TICKET_INVALID`, `GUARD_MODULE_OR_HOOK_TAMPER`, `HONEYPOT_EVENT_TRIGGERED`, `SILENT_AIM_SUSPECT`, ...).
2. **Flag Queue (`ac_flags WHERE status = 'pending'`)**:
   - Hiển thị người chơi, tài khoản `dfive_auth`, `coords`, `ping`, `hwid_evasion` badge, và nút mở modal xem chi tiết `evidence_json`.
   - 3 nút thao tác nhanh: **Bỏ qua (`dismiss`)**, **Kick (`kick`)**, **Ban tài khoản (`ban` + chọn thời hạn)**.
3. **Ban Manager (`ac_bans`)**:
   - Tìm kiếm theo `username`, `account_id`, `ban_code`, `reason`.
   - Thao tác **Unban**, **Sửa thời hạn**, và bộ lọc riêng xem các tài khoản có cờ **Trùng HWID (ban-evasion)**.
   - Đồng bộ trực tiếp với tab **Accounts** sẵn có của `dfive_auth`.
4. **Config nhanh**:
   - Công tắc bật/tắt **Chế độ `Log-only`** (gửi lệnh `dfive_ac_logonly 1|0` khi mới mở server thật).
   - Ô cấu hình **2 Discord Webhook URL** (Staff Detailed Webhook & Public Ban-Wall Webhook — lưu server-side, mask hiển thị trên UI).
   - Nút **Reload Blacklist / Honeypot** và **Chạy Audit `fxmanifest.lua`**.

---

## 3. Giới hạn quyền ở `Launcher_DFive`
- `Launcher_DFive` (kể cả chế độ Admin/Dev Mode) **CHỈ** được đọc log client cục bộ để hỗ trợ người chơi debug.
- **TUYỆT ĐỐI KHÔNG** nhúng `X-DFive-Internal-Key`, `dfive_bridge_ticket_secret`, `DFIVE_MANIFEST_PRIVATE_KEY`, hay bất kỳ Discord Webhook URL nào vào `Launcher_DFive` hoặc `DFiveClient`.
