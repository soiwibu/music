# Máy Hát Drive: hướng dẫn cài đặt

App là 1 trang web (file `index.html` và mấy file icon đi kèm). Nó đọc nhạc từ 1 thư mục Google Drive được share "Anyone with the link", không cần ai đăng nhập.

## Bước 1. Chuẩn bị thư mục nhạc
1. Trên Google Drive, tạo 1 thư mục (vd: `Nhac`), bỏ file nhạc vào. Có thể chia thư mục con, app sẽ hiện thành từng nhóm.
2. Nên dùng **mp3** hoặc **m4a**. iPhone không phát được FLAC/OGG.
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

## Bước 3. Dán cài đặt vào app
Mở `index.html`, tìm đoạn `CÀI ĐẶT` ở đầu file, sửa 2 dòng:
```js
API_KEY: "AIza...key-cua-ong...",
DEFAULT_FOLDER: "https://drive.google.com/drive/folders/....",
```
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

## Lưu ý
- Ai có link app (hoặc link thư mục) đều nghe được nhạc trong thư mục đó. Đừng để file riêng tư trong đó.
- API key sẽ nằm công khai trong trang web. Vì vậy ở bước 2 phải khoá key chỉ cho Drive API và chỉ cho website của ông.
- Google có giới hạn lượt tải miễn phí mỗi ngày, xài cá nhân và bạn bè thì dư sức.
