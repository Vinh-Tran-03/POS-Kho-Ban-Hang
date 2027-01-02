# HƯỚNG DẪN ĐỌC HIỂU, CHỈNH SỬA & BIÊN DỊCH DỰ ÁN POS KHO & BÁN HÀNG (v5.8.0)

Tài liệu này được viết hoàn toàn bằng **tiếng Việt chi tiết từng phần**, giúp bạn tự mở mã nguồn trên máy tính (**VS Code** hoặc **Android Studio**), hiểu rõ cấu trúc từng tệp tin, biết chính xác cần mở file nào để chỉnh sửa tính năng và tự build ra **Android (.apk)**, **Web (GitHub Pages)** hoặc **iOS 15+ (.ipa)**.

---

## PHẦN 1: THÔNG TIN CHUNG CỦA DỰ ÁN

- **Tên ứng dụng:** POS Kho & Bán Hàng (`pos_flutter`)
- **Phiên bản hiện tại:** `5.8.0+36` (cấu hình tại `pubspec.yaml`)
- **Mã định danh (Application ID / Bundle ID):** `com.posandroid.pos_flutter`
- **Nền tảng hỗ trợ:**
  - **Android:** `minSdk = 24` (Android 7.0 trở lên), `compileSdk = 37`, hỗ trợ vân tay (`FlutterFragmentActivity`), camera quét liên tục, chọn ảnh QR/Barcode, đồng bộ WiFi LAN + Firebase SSE.
  - **iOS:** `platform :ios, '15.0'` (tương thích iPhone đời cũ từ iPhone 6s đến iPhone 16), hỗ trợ Face ID / Touch ID (`NSFaceIDUsageDescription`).
  - **Web (PWA):** Chạy mượt trên Chrome Android, Safari iOS và máy tính; dùng `sqflite_common_ffi_web 1.3.2` + `sqlite3.wasm` (3.9.3), đăng nhập vân tay / Face ID / Windows Hello qua **WebAuthn**, tải Excel trực tiếp trên trình duyệt.
- **Kho GitHub & Tên miền Web đang chạy:**
  - Kho mã nguồn: `https://github.com/Vinh-Tran-03/POS-Kho-Ban-Hang`
  - Trang Web Live (HTTPS): `https://vinh-tran-03.github.io/POS-Kho-Ban-Hang/`

---

## PHẦN 2: SƠ ĐỒ CÂY THƯ MỤC & CHỨC NĂNG TỪNG TỆP TIN

### 1. Thư mục gốc dự án
| Tệp / Thư mục | Chức năng chi tiết |
| :--- | :--- |
| `pubspec.yaml` | Khai báo **số phiên bản (`version: 5.8.0+36`)**, toàn bộ thư viện Flutter đang dùng (`sqflite`, `mobile_scanner`, `local_auth`, `excel`, `file_picker`, `archive`, `web`...) và khai báo file dữ liệu `assets/master_catalog.db.gz`. |
| `assets/master_catalog.db.gz` | Cơ sở dữ liệu danh mục **207.861 dòng (63.843 mã hàng)** từ file `DS_Barcode.xlsx` đã được đánh chỉ mục B-tree và nén gzip sẵn (0 MB RAM khi chạy, tra cứu dưới 1 ms). |
| `HUONG_DAN_CHINH_SUA_DU_AN.md` | Chính là tài liệu hướng dẫn chỉnh sửa chi tiết bằng tiếng Việt này. |
| `.github/workflows/build_android_ios.yml` | Kịch bản tự động **GitHub Actions**: mỗi khi đẩy code lên `main`, GitHub tự chạy test, deploy Web lên GitHub Pages và chạy máy Mac ảo (`macos-latest`) biên dịch ra file `.ipa` cho iOS 15+. |

---

### 2. Thư mục `lib/` — Toàn bộ mã nguồn ứng dụng Flutter

#### A. Khởi tạo, Điều hướng & Mô hình dữ liệu
| Tệp | Chức năng chi tiết & Chỗ hay cần sửa |
| :--- | :--- |
| `lib/main.dart` | **Điểm bắt đầu của toàn bộ ứng dụng.** Chứa: (1) khởi tạo SQLite Web (`databaseFactoryFfiWebNoWebWorker`), (2) cấu hình màu sắc chủ đạo (`Color(0xFF0F766E)`), (3) tự co giãn font chữ theo kích cỡ màn hình điện thoại/máy tính bảng, (4) thanh **Dynamic Island** + nút **Chat** có chấm đỏ báo tin chưa đọc, và (5) thanh điều hướng 5 tab ở dưới (`Nhập/Xuất`, `Tra cứu`, `Kho hàng`, `Báo cáo`, `Quản trị / Tài khoản`). |
| `lib/models/models.dart` | Định nghĩa toàn bộ **cấu trúc đối tượng dữ liệu (Model)** dùng chung trong app: `AppUser` (tài khoản), `Warehouse` (kho), `Product` (sản phẩm), `WarehouseStockEntry` (tồn theo từng kho), `StockTransaction` & `StockTransactionItem` (phiếu nhập/xuất/chuyển kho), `ActivityNotificationItem` (thông báo), `ParsedReceiptQr` (hóa đơn QR), và `ChatMessage` (tin nhắn nhóm, yêu cầu cập nhật, nhắn tin riêng 1-1). |
| `lib/utils/business_logic.dart` | Chứa các **hàm nghiệp vụ cốt lõi**: kiểm tra quy tắc hạn sử dụng 60% (`evaluateImportShelfLife`), tạo mã hàng 6 số ngẫu nhiên từ barcode (`generate6DigitSkuFromBarcode`), gộp/tách nhiều barcode trên cùng 1 mã hàng (`mergeBarcodes`, `splitBarcodes`), nhận diện sản phẩm rượu mạnh (`isLikelyLiquorProduct`), định dạng ngày giờ Việt Nam và số lẻ hàng kg (`formatQty`). |

#### B. Cơ sở dữ liệu cục bộ (`lib/db/`)
| Tệp | Chức năng chi tiết & Chỗ hay cần sửa |
| :--- | :--- |
| `lib/db/database_helper.dart` | **Trái tim lưu trữ dữ liệu SQLite (Schema v8 — 10 bảng).** Quản lý toàn bộ thao tác thêm/sửa/xóa/tìm kiếm: đăng nhập, khóa/xóa tài khoản, quản lý kho, sản phẩm đa barcode, tồn kho âm/bằng 0, nhập/xuất/chuyển kho nguyên tử, nhập hàng loạt chia lô 300 dòng, đếm & xóa một phần DB, xuất/gộp snapshot đồng bộ Firebase, và toàn bộ hệ thống tin nhắn nhóm + nhắn tin riêng 1-1. *(Lưu ý: tài khoản Quản lý mặc định `Admin` / `admin123` được khởi tạo trong hàm `_seedInitialData` ở khoảng dòng 260).* |

#### C. Các màn hình giao diện (`lib/screens/`)
| Tệp | Chức năng chi tiết & Chỗ hay cần sửa |
| :--- | :--- |
| `lib/screens/login_screen.dart` | **Màn hình Đăng nhập:** gồm (1) đăng nhập bằng Tài khoản/Mật khẩu, (2) nút **Đăng nhập bằng Vân tay / Face ID / WebAuthn** kèm ô tick *"Lưu vân tay cho lần đăng nhập sau"*, và (3) nút **Đăng nhập bằng mã QR** mở khung camera gọn gàng ở phía trên (có cả nút chọn ảnh QR từ máy). |
| `lib/screens/operations_screen.dart` | **Màn hình Nhập hàng / Xuất hàng / Chuyển kho (Tab 1):** chứa 3 phân hệ lớn: (1) **Nhập hàng** (quét barcode/mã hàng tự điền từ DB hoặc file `.tsv.gz`, nhập hàng hàng loạt nhiều file Excel/CSV, đủ 5 ô Bảo vệ/Ngành hàng/LP/FM-Onduty/Ghi chú, nút Hủy), (2) **Xuất hàng** (quét barcode hoặc quét QR hóa đơn tách đa kho, hiển thị tồn kho cạnh tên kho, hỗ trợ số lẻ kg), (3) **Chuyển kho** (chuyển số lượng giữa các kho và tự ghi nhận báo cáo chuyển kho). |
| `lib/screens/lookup_screen.dart` | **Màn hình Tra cứu sản phẩm (Tab 2):** camera quét liên tục (kèm nút **Chọn ảnh**), giao diện để trống khi chưa nhập/quét, khi tìm thấy hiển thị chi tiết từng kho riêng biệt (không gộp chung tồn kho). |
| `lib/screens/inventory_screen.dart` | **Màn hình Kho hàng (Tab 3):** sắp xếp sản phẩm theo bảng chữ cái A-Z, tách riêng mục **Danh sách hàng hết tồn (stock = 0)**, cho phép Quản lý thêm/sửa/xóa kho, sửa sản phẩm (kể cả số lượng, mã hàng, đa barcode), xóa hàng loạt theo mã hàng bằng CSV/Excel, và mở **Kho rượu mạnh ẩn** (chỉ Quản lý thấy). |
| `lib/screens/liquor_vault_screen.dart` | **Trang ẩn Kho Rượu Mạnh (chỉ Quản lý):** giao diện riêng để quản lý danh sách rượu mạnh, nhập rượu hàng loạt bằng Excel/CSV và xuất rượu riêng bằng quét mã QR hóa đơn. |
| `lib/screens/reports_screen.dart` | **Màn hình Báo cáo (Tab 4):** lọc theo Ngày / Tuần / Tháng / Năm với 4 tab: Nhập hàng, Xuất hàng, Chuyển kho, Tồn kho — kèm nút **Xuất báo cáo Excel (.xlsx)** gồm 3 sheet. |
| `lib/screens/admin_screen.dart` | **Màn hình Quản trị & Tài khoản (Tab 5):** (1) đổi thông tin/mật khẩu cá nhân & xem/in thẻ QR đăng nhập, (2) quản lý tài khoản nhân viên (tạo mới tự sinh QR, khóa/mở khóa, xóa, phân quyền), (3) cấu hình kết nối Firebase (chọn file `.json`, dán code Node/Java/Python/Go, chế độ RTDB/Firestore, **3 nút tách biệt: `Lưu` / `Đồng bộ` / `Chuyển DB`**), (4) **Xóa hết DB (giữ User)** và **Xóa một phần cụ thể**, (5) **Danh mục Master Barcode (.tsv.gz)** (hiển thị dung lượng KB, nạp Excel/CSV không đẩy vào DB chính), (6) **Thông báo theo ngày** nằm trong khung cuộn có thanh trượt `Scrollbar`. |
| `lib/screens/chat_screen.dart` | **Màn hình Trò chuyện & Nhắn tin (mở từ nút `Chat` cạnh Dynamic Island):** gồm 2 tab: (1) **Trò chuyện chung** (chat nhóm toàn cửa hàng + nút bật chế độ **`Gửi yêu cầu cập nhật`** nổi bật & gửi thông báo cho Quản lý), và (2) **Nhắn tin riêng** (danh sách toàn bộ tài khoản, chạm vào từng người để nhắn tin riêng 1-1). |

#### D. Các dịch vụ nền & Xử lý dữ liệu (`lib/services/`)
| Tệp | Chức năng chi tiết |
| :--- | :--- |
| `lib/services/firebase_realtime_sync.dart` | **Bộ đồng bộ Firebase thời gian thực đa thiết bị:** hỗ trợ cả **Realtime Database (RTDB)** và **Cloud Firestore**; có 3 lớp đồng bộ cấu hình DB mới (Global Cloud Config Registry SSE ~200ms + Redirect node cũ + WiFi LAN), đồng bộ tách biệt gói danh mục siêu nhẹ `.tsv.gz` trên nhánh `/pos_catalog_files/<storeId>` (không chạm dữ liệu kho), và tự động xử lý chuyển mạng WiFi/4G. |
| `lib/services/firebase_config_parser.dart` | Tự động đọc và phân tích chuỗi kết nối từ file `google-services.json`, `serviceAccountKey.json` hoặc đoạn mã Node.js / Java / Python / Go. |
| `lib/services/lan_config_sync.dart` | Phát hiện và truyền tự động cấu hình Firebase qua mạng WiFi nội bộ (UDP cổng `45888`, tự bỏ qua khi chạy trên Web). |
| `lib/services/master_catalog_service.dart` | Quản lý danh mục Master Barcode siêu nhẹ: lưu file Excel/CSV Admin nạp thành **`custom_master_catalog.tsv.gz`** + chỉ mục B-tree **`custom_master_catalog_idx.db`** (tách rời hoàn toàn khỏi DB chính; trên Web lưu trong `localStorage` + RAM), tra cứu `< 1ms`, ưu tiên file Admin nạp rồi mới đến 207.861 dòng `master_catalog.db.gz`. |
| `lib/services/bulk_import_service.dart` | Đọc file Excel (`.xlsx` — quét tất cả các sheet, tự bỏ qua dòng tiêu đề thừa) và `.csv` trong luồng nền (`compute`); chứa hàm **`enrichRowsWithCatalog`** tự động lấy **Mã hàng** tra ngược danh mục để điền **Mã vạch** và **Quy cách** nếu file nhập để trống. |
| `lib/services/excel_report_service.dart` | Tạo file báo cáo Excel `.xlsx` gồm 3 sheet (`Bao_Cao_Nhap_Hang`, `Bao_Cao_Xuat_Hang`, `Bao_Cao_Chuyen_Kho`); trên Mobile mở hộp thoại Chia sẻ, trên Web tải trực tiếp file xuống trình duyệt. |
| `lib/services/invoice_qr_parser.dart` | Phân tích văn bản hóa đơn điện tử (đặc biệt hóa đơn MM Mega Market mục "Chi Tiết") để tách đúng Số HĐ, Ngày/Giờ xuất, Mã hàng, Tên hàng, Số lượng (kể cả số lẻ kg), Đơn giá. |
| `lib/services/biometric_auth_service.dart` | Xác thực sinh trắc học đa nền tảng: dùng `local_auth` trên Android/iOS 15+ và dùng **WebAuthn** (`navigator.credentials`) trên trình duyệt Web. |
| `lib/services/image_barcode_scanner_service.dart` | Chọn ảnh từ bộ nhớ/thư viện máy và giải mã QR / Barcode: dùng `MobileScannerController.analyzeImage` trên Android/iOS và `BarcodeDetector` + `ZXing` trên Web. |
| `lib/services/notification_service.dart` | Đẩy thông báo vào **Dynamic Island** trong app và kênh thông báo ngoài màn hình trên Android (tự bỏ qua kênh Android khi chạy trên Web). |
| `lib/services/beep_service.dart` | Phát tiếng "tít" báo hiệu mỗi khi quét thành công mã vạch/QR (gọi `ToneGenerator` gốc của Android qua `MethodChannel`). |
| `lib/services/web_platform_bridge_stub.dart` & `web_platform_bridge_web.dart` | Cầu nối JS interop riêng cho Web (gọi các hàm WebAuthn, tải file Excel Blob, lưu `localStorage`, quét ảnh QR/Barcode trong `web/index.html`) mà không gây lỗi khi build Android/iOS. |

#### E. Các thành phần giao diện tái sử dụng (`lib/widgets/`)
| Tệp | Chức năng chi tiết |
| :--- | :--- |
| `lib/widgets/inline_scanner_box.dart` | Khung camera quét liên tục dùng chung cho 6 màn hình (có bộ điều phối `CameraHandover` chống xung đột camera khi chuyển tab, nút đèn Flash, nút Đóng và nút **Chọn ảnh**). |
| `lib/widgets/barcode_scanner_modal.dart` | Cửa sổ camera toàn màn hình (dùng khi Quản lý quét sửa mã vạch sản phẩm), có nút **Chọn ảnh QR / Barcode từ máy**. |
| `lib/widgets/dynamic_island.dart` | Thanh thông báo **Dynamic Island** tương tác kiểu iOS nằm trên cùng màn hình, tự thu gọn khi rảnh (tiết kiệm pin, 0% CPU lúc nghỉ). |
| `lib/widgets/receipt_web_extractor_modal.dart` | Mở link hóa đơn QR bằng `WebView` trên Mobile (tự bấm tab "Chi Tiết" và bóc tách từng dòng sản phẩm); trên Web hiển thị ô dán nội dung "Chi Tiết" để bóc tách trực tiếp. |
| `lib/widgets/user_qr_card_dialog.dart` | Tạo mã hóa QR tài khoản (`UserQrCodec`), hiển thị thẻ QR nhân viên và hỗ trợ xuất/in PDF thẻ đăng nhập. |

#### F. Thư mục nền tảng (`android/`, `ios/`, `web/`, `test/`)
| Tệp quan trọng | Vai trò |
| :--- | :--- |
| `android/app/build.gradle.kts` | Cấu hình `applicationId`, `minSdk = 24`, `compileSdk = 37`, bật `coreLibraryDesugaring`. |
| `android/app/src/main/AndroidManifest.xml` | Khai báo quyền Camera, Internet, WiFi Multicast, Thông báo, Vân tay (`USE_BIOMETRIC`, `USE_FINGERPRINT`). |
| `android/app/src/main/kotlin/.../MainActivity.kt` | Kế thừa `FlutterFragmentActivity` (bắt buộc cho vân tay), xử lý tiếng bíp, khóa WiFi Multicast và lắng nghe sự kiện chuyển mạng WiFi/4G. |
| `ios/Podfile` & `ios/Runner/Info.plist` | Cố định `platform :ios, '15.0'` (chạy được trên iPhone 6s trở lên), khai báo quyền Camera, Thư viện ảnh và Face ID / Touch ID (`NSFaceIDUsageDescription`). |
| `web/index.html`, `web/manifest.json`, `web/install_ios.html`, `web/manifest.plist` | Cấu hình PWA cài 1 chạm trên iOS, kịch bản WebAuthn vân tay, bộ giải mã ảnh QR/Barcode Web và tệp `web/sqlite3.wasm` (`3.9.3`). |
| `test/widget_test.dart` | Bộ **17 bài kiểm thử tự động** kiểm tra toàn bộ nghiệp vụ cốt lõi (HSD 60%, SKU, hóa đơn QR, hàng kg, nhập/xóa hàng loạt, đa barcode, Firebase parser, nén `.tsv.gz`, tự điền Barcode/Quy cách, và Chat 1-1). |

---

## PHẦN 3: BẢN ĐỒ CHỈNH SỬA NHANH (MUỐN SỬA GÌ → MỞ FILE NÀO?)

| Bạn muốn chỉnh sửa... | Mở tệp tin | Mục / Hàm cần tìm |
| :--- | :--- | :--- |
| **Tên ứng dụng hiển thị** | `android/app/src/main/AndroidManifest.xml`, `ios/Runner/Info.plist`, `web/manifest.json`, `lib/main.dart` | `android:label`, `CFBundleDisplayName`, `"name"`, `title:` |
| **Màu sắc chủ đạo toàn app** | `lib/main.dart` | `seedColor: const Color(0xFF0F766E)` (mã màu xanh ngọc hiện tại) |
| **Tài khoản Admin mặc định** | `lib/db/database_helper.dart` | Hàm `_seedInitialData` (`'Admin'` / `'admin123'`) |
| **Quy tắc hạn sử dụng (60%)** | `lib/utils/business_logic.dart` | Hàm `evaluateImportShelfLife` |
| **Các ô nhập/xuất (Bảo vệ, LP, FM...)** | `lib/screens/operations_screen.dart` | Các `TextEditingController` đầu file & form `_buildImportTab` / `_buildExportTab` |
| **Cột trong file báo cáo Excel** | `lib/services/excel_report_service.dart` | Hàm `exportReportExcel` (3 sheet: `Bao_Cao_Nhap_Hang`, `Bao_Cao_Xuat_Hang`, `Bao_Cao_Chuyen_Kho`) |
| **Tốc độ đồng bộ Firebase (mặc định 3 giây)** | `lib/services/firebase_realtime_sync.dart` | `_heartbeatTimer = Timer.periodic(const Duration(seconds: 3), ...)` |
| **3 nút Lưu / Đồng bộ / Chuyển DB** | `lib/screens/admin_screen.dart` | Hàm `_saveFirebaseSettings` (`mode: 'save' \| 'sync' \| 'migrate'`) |
| **Giao diện Trò chuyện chung & Nhắn tin riêng** | `lib/screens/chat_screen.dart` | `_buildGroupTab()` và `_buildDirectMessagesTab()` |
| **Cửa sổ Camera & Nút Chọn ảnh** | `lib/widgets/inline_scanner_box.dart` | Widget `InlineScannerBox` & hàm `_pickAndScanImage()` |
| **Số phiên bản khi phát hành bản mới** | `pubspec.yaml` | Dòng `version: 5.8.0+36` (tăng số sau dấu `+` mỗi lần build mới) |

---

## PHẦN 4: CẤU TRÚC CƠ SỞ DỮ LIỆU SQLITE (SCHEMA v8 — 10 BẢNG)

Toàn bộ cấu trúc nằm trong `lib/db/database_helper.dart`:
1. **`users`**: Tài khoản đăng nhập (`id`, `username`, `password`, `full_name`, `role` = `'admin'`/`'staff'`, `is_locked`, `created_at`).
2. **`warehouses`**: Danh sách kho hàng (`id`, `name`, `code`, `created_at`).
3. **`products`**: Danh mục sản phẩm (`id`, `barcode` — hỗ trợ nhiều barcode cách nhau dấu phẩy, `sku`, `name`, `cost_price`, `sell_price`, `unit` — quy cách, `category`, `is_liquor`, `created_at`).
4. **`warehouse_stocks`**: Tồn kho riêng theo từng kho & từng lô NSX/HSD (`id`, `warehouse_id`, `product_id`, `quantity` — cho phép 0 hoặc âm, `import_date`, `mfg_date`, `exp_date`, `batch_code`).
5. **`stock_transactions`**: Phiếu giao dịch (`type` = `'import'` | `'export'` | `'transfer'`, `tx_date`, `tx_time`, `warehouse_id`, `warehouse_name`, `note`, `security_staff`, `category_staff`, `lp_staff`, `fm_onduty_staff`, `invoice_no`, `created_by_name`).
6. **`stock_transaction_items`**: Chi tiết từng dòng sản phẩm của phiếu (kèm `warehouse_id` & `warehouse_name` riêng từng dòng cho xuất đa kho).
7. **`activity_notifications`**: Lịch sử thông báo theo ngày cho Quản lý.
8. **`app_settings`**: Lưu cấu hình cục bộ (`firebase_config`, tài khoản vân tay đã liên kết, mốc tin nhắn đã đọc `chat_seen_*`).
9. **`master_catalog_custom`**: Bảng kế thừa cũ (từ v5.4.0 trở đi dữ liệu Excel danh mục được lưu tách rời sang file nén siêu nhẹ `custom_master_catalog.tsv.gz`).
10. **`chat_messages`**: Tin nhắn trò chuyện chung (`room_id = 'group_all'`), yêu cầu cập nhật (`message_type = 'update_request'`) và nhắn tin riêng 1-1 (`room_id = 'dm:<userA>__<userB>'`).

> **Mẹo khi bạn tự thêm bảng hoặc cột mới:** Hãy tăng `version: 8` lên `version: 9` trong `lib/db/database_helper.dart`, thêm câu lệnh `ALTER TABLE` / `CREATE TABLE` trong `if (oldVersion < 9)` của hàm `_onUpgrade`, và dùng **nháy đơn `''`** cho mọi chuỗi rỗng trong SQL (không dùng nháy kép `""`) để tương thích 100% với SQLite Web WASM.

---

## PHẦN 5: HƯỚNG DẪN CÀI ĐẶT MÔI TRƯỜNG & CÁC LỆNH BUILD TRÊN MÁY TÍNH

### 1. Chuẩn bị phần mềm (chỉ cần cài 1 lần)
1. Cài **Flutter SDK** (bản `stable`, Dart 3.x): https://docs.flutter.dev/get-started/install
2. Cài **VS Code** (kèm extension *Flutter* & *Dart*) hoặc **Android Studio** (kèm Android SDK & JDK 17).
3. Giải nén file ZIP dự án này vào thư mục không có dấu tiếng Việt/khoảng trắng (ví dụ: `C:\pos_flutter`).

### 2. Các lệnh thường dùng (mở Terminal tại thư mục `pos_flutter`)
```bash
# 1. Tải toàn bộ thư viện của dự án
flutter pub get

# 2. Chạy toàn bộ 17 bài kiểm thử tự động (kiểm tra lỗi sau khi bạn sửa code)
flutter test

# 3. Chạy thử trực tiếp trên điện thoại Android cắm cáp USB hoặc trình duyệt Chrome
flutter run
flutter run -d chrome

# 4. Biên dịch file cài đặt Android (.apk) — file xuất ra tại: build/app/outputs/flutter-apk/app-release.apk
flutter build apk --release --target-platform android-arm64,android-arm

# 5. Biên dịch bản Web (dùng cho GitHub Pages) — thư mục xuất ra tại: build/web/
flutter build web --release --base-href "/POS-Kho-Ban-Hang/"
```

### 3. Lưu ý xử lý lỗi thường gặp khi tự build
- **Lỗi Java khi build Android APK:** Đảm bảo máy tính đang trỏ `JAVA_HOME` tới **JDK 17** (không dùng JDK 8 hoặc JDK 23).
- **Nếu bạn cập nhật `sqflite_common_ffi_web` trong `pubspec.yaml`:** Nhớ chạy lại lệnh `dart run sqflite_common_ffi_web:setup --force` để cập nhật file `web/sqlite3.wasm` khớp phiên bản.
- **Tự động build file `.ipa` iOS 15+ (không cần máy Mac):** Chỉ cần đẩy mã nguồn đã sửa lên nhánh `main` của kho GitHub `Vinh-Tran-03/POS-Kho-Ban-Hang`, tab **Actions** sẽ tự chạy máy Mac ảo biên dịch file `.ipa` để bạn tải về cài qua **Sideloadly / AltStore**.
