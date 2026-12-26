# roblox-rejoin (bản sạch, Android/Termux)

Giám sát Roblox trên Android/Termux và **tự mở lại khi văng/crash/mất kết nối**.
Chạy hoàn toàn cục bộ: không gửi dữ liệu đi đâu, không đụng vào cookie/tài khoản,
không kênh điều khiển từ xa. Mọi hành vi nằm trong hai file bạn đọc được:
`roblox-rejoin.sh` và `rejoin.conf`.

## Cần gì

- **Termux** (bản F-Droid/GitHub, không dùng bản Play Store cũ).
- **Root** — khuyến nghị mạnh. Android chặn tiến trình thường đọc trạng thái app
  khác, nên không có root thì không giám sát đáng tin được (xem *Hạn chế*).
- Tùy chọn: **Termux:Boot** nếu muốn tự chạy khi khởi động.

## Cài nhanh (dán nguyên khối vào Termux)

Dán cả khối dưới vào Termux rồi Enter — nó nâng cấp gói (sửa luôn lỗi
`git` / `libcrypto`), cài `git` + `openssl`, tải repo, cấp quyền chạy và chạy
`detect`:

```bash
yes | pkg upgrade && pkg install -y git openssl && \
cd ~ && rm -rf roblox-rejoin && \
git clone https://github.com/Nuttnee/roblox-rejoin.git && \
cd roblox-rejoin && chmod +x roblox-rejoin.sh && \
sed -i 's/\r$//' roblox-rejoin.sh rejoin.conf && \
./roblox-rejoin.sh detect
```

Sau đó nhập cấu hình từng bước (dễ nhất, script tự hỏi rồi tự ghi vào file):

```bash
./roblox-rejoin.sh setup
./roblox-rejoin.sh run
```

Lần sau muốn cập nhật bản mới nhất:

```bash
cd ~/roblox-rejoin && git pull
```

## Cấu hình (3 bước)

1. Tìm tên gói Roblox trên máy và kiểm tra root:
   ```bash
   ./roblox-rejoin.sh detect
   ```
2. Mở `rejoin.conf`, điền:
   - `PACKAGE=` tên gói lấy từ bước 1 (vd `com.roblox.client`).
   - Chọn MỘT đích rejoin:
     - `PLACE_ID=` số Place ID (vào server công khai), **hoặc**
     - `PRIVATE_SERVER_LINK=` dán link VIP server (vào đúng server riêng) —
       link này được **ưu tiên hơn** `PLACE_ID`.
   - `DEEPLINK=` mặc định `roblox://placeID={PLACE_ID}` (deeplink app Android).
     Nếu bản Roblox của bạn không mở đúng, để `DEEPLINK=""` (chỉ mở app).
   - `HARD_REJOIN=1` để force-stop app trước khi mở lại; `CLEAR_CACHE=1` để xóa
     cache trước khi mở (cần root, **không** xóa dữ liệu đăng nhập).
3. Chạy thử mở app:
   ```bash
   ./roblox-rejoin.sh open
   ```

## Rejoin bằng private server link (VIP)

Trên web/app Roblox, vào VIP server của bạn → tạo/sao chép link mời. Dạng link:

```
https://www.roblox.com/share?code=XXXXXXXX&type=Server
https://www.roblox.com/games/<placeId>?privateServerLinkCode=XXXXXXXX
```

Dán nguyên link vào `PRIVATE_SERVER_LINK=` trong `rejoin.conf`. Khi đó mỗi lần
văng, script mở thẳng link này để vào lại **đúng VIP server** đó, ưu tiên hơn
`PLACE_ID`. Để trống nếu muốn vào server công khai theo `PLACE_ID`.

## Nhiều app clone (multi-instance)

Nếu bạn chạy nhiều Roblox clone (ví dụ app nhân bản để farm nhiều acc), khai báo
tất cả gói vào `PACKAGES`, cách nhau bằng dấu cách — nó thay cho `PACKAGE`:

```
PACKAGES="vip.qixovboecvuq vip.bborxqoypqmv"
```

Lấy tên gói clone: `su -c "pm list packages -3" | grep -iE 'roblox|vip\.'`

Với app clone, Android **bỏ qua `-p`** và luôn đẩy link vào clone mặc định, nên
phải gọi đích danh **component** của từng clone. Đặt `LAUNCH_ACTIVITY` (phần sau
dấu `/`), lấy bằng:

```bash
su -c "cmd package query-activities --brief -a android.intent.action.VIEW -d 'https://www.roblox.com/share?code=x&type=Server'"
```

thường là `com.roblox.client.ActivityProtocolLaunch`. Khi đó config:

```
PACKAGES="vip.qixovboecvuq vip.bborxqoypqmv"
LAUNCH_ACTIVITY="com.roblox.client.ActivityProtocolLaunch"
PRIVATE_SERVER_LINK="https://www.roblox.com/share?code=...&type=Server"
```

Script mở từng clone bằng `am start -n <gói>/<LAUNCH_ACTIVITY> -d <đích>` (đúng
clone, không lộn), và canh rejoin từng clone. Vì chỉ một app foreground được tại
một thời điểm, chế độ nhiều clone **chỉ canh theo tiến trình bị chết** (bỏ qua
foreground/logcat). Roblox gốc (1 app) thì để `LAUNCH_ACTIVITY` trống.

## Rejoin TỪ TRONG GAME (kiểu QH) — `autorejoin.lua`

Nhanh nhất là bắt disconnect **ngay trong game** rồi teleport lại, khỏi tắt/mở
app. Cần một executor (Delta…) trong từng clone. Dán 1 dòng này vào executor:

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/Nuttnee/roblox-rejoin/main/autorejoin.lua"))()
```

Nó: nhớ PlaceId + JobId server đang ở → khi mất kết nối (hoặc hiện prompt
"Reconnect") teleport lại đúng VIP server; kèm **anti-AFK** chặn kick 20 phút.
Không đụng cookie, không gửi gì ra ngoài — khác hẳn QH (QH thêm cookie pool +
điều khiển từ xa để gom acc; phần đó bị bỏ).

Dùng kèm bản bash: đặt `REJOIN_EVERY=0` và để bash chỉ lo **app bị crash hẳn**
(mở lại app), còn Lua lo **rớt khi đang trong game** (teleport lại, nhanh).

## Dùng

```bash
./roblox-rejoin.sh setup    # nhập cấu hình từng bước (dễ nhất)
./roblox-rejoin.sh run      # giám sát + tự rejoin (Ctrl+C để dừng)
./roblox-rejoin.sh stop     # dừng tiến trình giám sát đang chạy
./roblox-rejoin.sh open     # chỉ mở app một lần
./roblox-rejoin.sh detect   # dò gói Roblox + root + app đang hiển thị
```

Chạy nền và ghi log:
```bash
nohup ./roblox-rejoin.sh run >/dev/null 2>&1 &
tail -f ~/roblox-rejoin.log
```

## Tự chạy khi khởi động (tùy chọn)

```bash
./roblox-rejoin.sh install-boot
```
Lệnh này tạo `~/.termux/boot/roblox-rejoin.boot.sh`. Cần cài app **Termux:Boot**
và mở nó một lần để Android cho phép tự chạy.

## Nó phát hiện văng thế nào

Mỗi `CHECK_INTERVAL` giây, script coi là cần rejoin khi:

1. **Tiến trình Roblox chết** (`pidof` rỗng) — crash hoặc bị đóng; hoặc
2. **Roblox rời foreground** (nếu `REQUIRE_FOREGROUND=1`) — văng về home; hoặc
3. **Log báo mất kết nối** — nếu `WATCH_LOGCAT=1`, một tiến trình nền lọc
   `logcat` theo `DISCONNECT_REGEX` để bắt trường hợp bị kick/rớt *khi vẫn đang
   trong app*.

Khi cần rejoin: chờ mạng lên (kết nối TCP tới `NET_CHECK`) → đợi `REJOIN_DELAY`
giây → (nếu `HARD_REJOIN=1`) force-stop app, tùy chọn xóa cache → mở lại vào đích
theo thứ tự ưu tiên **PRIVATE_SERVER_LINK → PLACE_ID → launcher**. Sau mỗi lần mở
có `LAUNCH_GRACE` giây ân hạn để qua màn loading, tránh mở lại liên tục.

## Hạn chế (nói thẳng)

- **Không root**: `pidof`, `dumpsys`, `logcat` của app khác đều bị chặn, nên cả
  ba cách phát hiện ở trên đều không chạy. Khi đó script chỉ còn dùng được lệnh
  `open`. Đây là giới hạn của Android, không phải thiếu tính năng.
- `DISCONNECT_REGEX` là mẫu phỏng đoán chung. Nếu bản Roblox của bạn ghi log
  khác, hãy chạy `su -c logcat` lúc bị rớt, xem dòng nào xuất hiện rồi thêm vào
  regex trong `rejoin.conf`.
- Deeplink `roblox://` có thể khác giữa Roblox quốc tế và bản VNG. Nếu không vào
  đúng place, để `DEEPLINK=""` và chấp nhận chỉ mở app.
- Chưa chạy thử trên thiết bị Android thật ở đây; đã kiểm cú pháp bash. Lần chạy
  đầu nên theo dõi `~/roblox-rejoin.log` để chỉnh `LAUNCH_GRACE`/regex cho khớp máy.

## Khác gì tool gốc

Bản này **chỉ** làm việc rejoin. Đã bỏ hết: kênh WebSocket điều khiển từ xa,
remote shell, chụp màn hình từ xa, pool/inject cookie tài khoản, license theo
HWID, và cơ chế tự cập nhật bằng `git clone`. Không có binary đóng — chỉ script.
