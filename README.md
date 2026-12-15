# DriveCam — App iOS Chuyên Xem Lại Camera Home Assistant Trên Google Drive

Thiết kế gọn nhẹ, chuyên biệt cho cấu trúc lưu trữ của add-on **NEC Camera Hub (Home Assistant)**:
```text
Camera-NEC/
  ├── imou/ | imou_san/ | dahua_bep/ | dahua_he/ | san_sau/ | chuong_bo/
  │     └── YYYY-MM-DD/
  │           └── HH/
  │                 └── MM-SS.mp4  (60s hoặc 180s, H.265 + AAC-LC)
```

## Điểm tối ưu giúp phát mượt như app gốc
1. **Chế độ Tự động (AVQueuePlayer + VLC VideoToolbox):**
   - Video mới (`hvc1 + faststart`) phát bằng `AVQueuePlayer` phần cứng → chuyển đoạn **0ms không nháy đen**, tua tức thì.
   - Video cũ (`hev1`) tự động nhận diện và chuyển sang `MobileVLCKit` (VideoToolbox) → hiện hình & tiếng ngay, không bao giờ đen màn hình.
2. **Nạp giờ mới nhất trước (< 1 giây):** Phát ngay đoạn mới nhất trong khi nạp ngầm các giờ còn lại lên thanh **Timeline 24h**.
3. **Tải đệm song song 2 clip kế tiếp** vào bộ nhớ đệm LRU trên máy (mặc định 600 MB), hỗ trợ tua nhanh `0.5×` – `8×`, zoom toàn màn hình `1×` – `4×`, và lưu clip về thư viện Ảnh iPhone.
4. **Build `.ipa` tự động:** Đẩy lên GitHub (`main`/`master`), GitHub Actions (`.github/workflows/build-ipa.yml`) tự sinh dự án bằng XcodeGen và xuất `DriveCam.ipa` tại mục Releases.
