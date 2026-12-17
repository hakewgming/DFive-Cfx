# DFive-Cfx

Kho mã nguồn nội bộ dùng để biên dịch **Cfx Client (`five`)** và **FXServer** đồng bộ phiên bản cho hệ sinh thái **DFive (Dual Fate Roleplay)**, tách hoàn toàn độc lập khỏi `Launcher_DFive`.

## Quy ước nhánh Git

- `master`: giữ nguyên bản sạch theo `upstream/master` để fetch/merge bản vá GTA V định kỳ.
- `dfive-custom`: nhánh phát triển, tùy biến nhận diện `DFive Client` và chứa cấu hình/script đóng gói cho `Launcher_DFive`.

## Cấu trúc chính

- `code/`: mã nguồn C++/C# của Client (`five`), `FXServer` (`server`) và các component dùng chung.
- `data/`: tài nguyên runtime mặc định của Client và Server.
- `docs/`: tài liệu kỹ thuật, bao gồm hướng dẫn biên dịch tại [`docs/building.md`](docs/building.md).
- `ext/`: công cụ phụ trợ, native tooling và giao diện.
- `vendor/`: các thư viện bên thứ ba quản lý qua Git submodules.
- `fxd.cmd` / `fxd.ps1`, `prebuild.cmd`: công cụ tạo solution và chuẩn bị native bindings trên Windows.

## Yêu cầu môi trường build (Windows)

Xem chi tiết đầy đủ tại [`docs/building.md`](docs/building.md). Tóm tắt các thành phần bắt buộc trên Windows:

- **Visual Studio 2022** (Community trở lên):
  - Workloads: *Desktop development with C++*, *.NET desktop development*, *Windows application development*.
  - Individual components: *.NET Framework 4.6 targeting pack*, *Windows 11 SDK (10.0.22000.0)*.
- **PowerShell 7+** (`pwsh`).
- **Python 3.8+** kèm `py` launcher (nếu dùng Python 3.12+, cài thêm `pip install setuptools`).
- **Node.js** và **Yarn** trong `PATH`.

Khởi tạo nhanh trên Windows (`cmd.exe`):

```bat
git clone -b dfive-custom -c core.symlinks=true https://github.com/hakewgming/DFive-Cfx.git
cd DFive-Cfx
git remote add upstream https://github.com/citizenfx/fivem.git
git submodule update --jobs=16 --init

fxd get-chrome
prebuild
fxd gen -game five
fxd gen -game server
```

## Đóng gói & tích hợp `Launcher_DFive`

- Client hỗ trợ nhận trực tiếp tham số dòng lệnh `+connect <host>:<port>` để `Launcher_DFive` khởi chạy thẳng sau khi `dfive_bridge` cấp vé kết nối (300s).
- Đầu ra bản phát hành được đóng gói vào thư mục `dist/DFiveClient/` (không commit vào Git), kèm:
  - Gói nén `.zip` phân phối cho người chơi.
  - File `manifest.json` chứa phiên bản (`version`) và mã băm `SHA-256` của từng file để `Launcher_DFive` xác minh toàn vẹn và tự động cập nhật.

## Nguồn gốc & Giấy phép

Dự án này được xây dựng dựa trên mã nguồn CitizenFX ([`citizenfx/fivem`](https://github.com/citizenfx/fivem)). Toàn bộ điều khoản sử dụng và thông báo thành phần bên thứ ba được giữ nguyên tại [`LICENSE`](LICENSE) và [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).