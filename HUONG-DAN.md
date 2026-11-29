# Máy Hát Drive: hướng dẫn cài đặt

App là 1 trang web (file `index.html`, `sw.js` và mấy file icon đi kèm). Nó đọc nhạc từ 1 thư mục Google Drive được share "Anyone with the link". Người nghe đăng nhập Google một lần (bước 2b) để Google không chặn tải nhạc.

## Bước 1. Chuẩn bị thư mục nhạc
1. Trên Google Drive, tạo 1 thư mục (vd: `Nhac`), bỏ file nhạc vào. Có thể chia thư mục con, app sẽ hiện thành từng nhóm.
2. App phát được mp3, m4a, FLAC và Opus (Opus trên iPhone cần iOS 17 trở lên).
3. Bấm chuột phải vào thư mục → **Share** → mục *General access* chọn **Anyone with the link** (quyền *Viewer*) → **Copy link**.

## Bước 2. Tạo API key Google (khoảng 5 phút, miễn phí)
API key là cái "thẻ ra vào" để app được đọc danh sách bài trong thư mục công khai.
1. Vào https://console.cloud.google.com, đăng nhập Gmail của ông.
2. Góc trên bên trái, bấm chọn project → **New Project** → đặt tên (vd `may-hat`) → **Create**.
3. Ô tìm kiếm phía trên gõ **Google Drive API** → bấm vào → **Enable**.
4. Menu bên trái: **APIs & Services → Credentials** → **Create credentials → API key**. Copy cái key (dạng `AIza...`).
5. Bấm vào key vừa tạo để khoá nó lại cho an toàn:
   - *API restrictions*: chọn **Restrict key** → tick **Google Drive API**.
   - *Application restrictions*: chọn **Websites**, thêm địa chỉ web của app (làm sau bước 3, vd `https://ten-ong.github.io/*`).
   - **Save**.

## Bước 2b. Đăng nhập Google (bắt buộc, khoảng 5 phút)
Tải nhạc ẩn danh nhiều quá thì Google tạm chặn cả mạng nhà. Khi đăng nhập, app tải nhạc bằng tài khoản Google của người nghe nên ít bị chặn hơn.
Làm trong **cùng project** với API key ở bước 2:
1. Ô tìm kiếm trên cùng gõ **Google Auth Platform** (hoặc ở trang Credentials bấm **Configure consent screen**) → **Get started**.
   App name: `Máy Hát Drive`, User support email: Gmail của ông, Audience: **External**, Contact email: Gmail của ông → tick đồng ý → **Create**.
2. Menu trái **Audience** → **Test users** → **Add users**: thêm Gmail của ông và của ai được nghe (tối đa 100 người). Chỉ những Gmail này đăng nhập được.
3. Menu trái **Data Access** → **Add or remove scopes** → tick `.../auth/drive.readonly` → **Update** → **Save**.
4. Menu trái **Clients** (hoặc Credentials → **Create credentials → OAuth client ID**) → Application type **Web application**:
   - Authorized JavaScript origins: `https://ten-ong.github.io`
   - Authorized redirect URIs: `https://ten-ong.github.io/ten-repo/` (đúng địa chỉ app, có dấu `/` cuối)
   - Muốn chạy thử trên máy: thêm `http://localhost:8000` vào origins và `http://localhost:8000/` vào redirect URIs, rồi mở app bằng `python3 -m http.server 8000`.
   - **Create** → copy **Client ID** (đuôi `.apps.googleusercontent.com`). **Client secret** không dùng tới, đừng đưa ai.

Lần đầu đăng nhập Google báo "app chưa được xác minh": app cá nhân nào cũng vậy, bấm **Continue** rồi tick ô cho phép xem file Drive.
Google ghi là app được xem mọi file Drive (Google không có quyền "chỉ 1 thư mục" cho kiểu app này), nhưng app chỉ đọc đúng thư mục nhạc trong link.
Phiên đăng nhập của Google kéo dài 1 tiếng; app tự đăng nhập lại khi mở lên, không cần bấm gì.

## Bước 3. Dán cài đặt vào app
Mở `index.html`, tìm đoạn `CÀI ĐẶT` ở đầu file, sửa 3 dòng:
```js
API_KEY: "AIza...key-cua-ong...",
CLIENT_ID: "1234-abc....apps.googleusercontent.com",
DEFAULT_FOLDER: "https://drive.google.com/drive/folders/....",
```
Để trống `CLIENT_ID` thì app không đòi đăng nhập (chỉ dùng API key như trước).
Chưa có API key thì app tự chạy chế độ xài thử với nhạc mẫu.

## Bước 4. Đưa lên mạng (GitHub Pages, miễn phí)
1. Tạo tài khoản https://github.com (nếu chưa có).
2. Tạo repo mới (vd `may-hat`), chế độ **Public**.
3. Báo Claude, Claude sẽ đẩy code lên và bật GitHub Pages.
4. Link app sẽ có dạng `https://ten-ong.github.io/may-hat/`. Gửi link này cho ai cũng mở được.

## Thông tin bài hát
App tự đọc tên bài, ca sĩ, album, năm và ảnh bìa có sẵn trong file nhạc (mp3, m4a, flac). File nào không có thông tin thì app dùng tên file và tự tạo ảnh bìa màu. Thông tin đọc xong được nhớ lại, lần sau mở nhanh hơn.

Ở đầu app có ô dán link: dán link thư mục để nghe cả thư mục, hoặc link 1 file để nghe 1 bài.

## Trên iPhone
Mở link bằng **Safari** → nút **Chia sẻ** → **Thêm vào MH chính**. App hiện icon như app thật, tắt màn hình vẫn nghe tiếp và điều khiển được ở màn hình khoá.

## Trên Android: app riêng (APK)
Ngoài cách mở trang web, Android có app riêng "Máy Hát" (cùng giao diện, lấy từ trang web nên trang web cập nhật là app cập nhật theo):
- Trình phát luôn nằm trong thanh thông báo và bảng điều khiển nhanh, kể cả khi đang dừng nhạc.
- Không dùng app (không phát nhạc) khoảng 1 phút thì app tự nhả phần giao diện cho nhẹ RAM; bấm Phát trong thông báo hoặc mở app là chạy lại đúng bài, đúng chỗ.
- Đăng nhập Google bằng tài khoản trên máy Android. Cần thêm 1 Client loại **Android** trong Google Auth Platform → Clients (cùng project):
  Package name `io.github.soiwibu.mayhat`, SHA-1 của khoá ký app (xem trong thư mục `android-app` của dự án).
- Bài đã tải nghe offline trong Chrome không chuyển sang app được (mỗi bên giữ riêng), trong app phải tải lại.
- Mã nguồn app ở thư mục `android/`. GitHub tự build mỗi lần đổi code (tab Actions). Khoá ký app KHÔNG để trên GitHub; mất khoá thì bản mới không cài đè được bản cũ.

## Lưu ý
- Ai có link app (hoặc link thư mục) đều nghe được nhạc trong thư mục đó. Đừng để file riêng tư trong đó.
- API key sẽ nằm công khai trong trang web. Vì vậy ở bước 2 phải khoá key chỉ cho Drive API và chỉ cho website của ông.
- Google có giới hạn lượt tải miễn phí mỗi ngày, xài cá nhân và bạn bè thì dư sức.
