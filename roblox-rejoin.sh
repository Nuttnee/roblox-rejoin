#!/data/data/com.termux/files/usr/bin/bash
# roblox-rejoin — giám sát Roblox trên Android/Termux và mở lại khi văng.
# Hoàn toàn cục bộ: không gửi dữ liệu đi đâu, không đụng cookie, không điều
# khiển từ xa. Mọi hành vi nằm trong file này.
#
# Dùng:  ./roblox-rejoin.sh [run|open|detect|stop|install-boot|help]

# ---- mặc định (ghi đè bởi rejoin.conf) ----
PACKAGE=""
DEEPLINK="roblox://placeID={PLACE_ID}"
PLACE_ID=""
PRIVATE_SERVER_LINK=""
HARD_REJOIN=1
CLEAR_CACHE=0
CHECK_INTERVAL=10
REJOIN_DELAY=8
LAUNCH_GRACE=45
REQUIRE_FOREGROUND=1
NET_CHECK=8.8.8.8:53
NET_MAX_TRIES=40
WATCH_LOGCAT=1
DISCONNECT_REGEX="disconnect|lost connection|kicked|DisconnectReason"
LOG_FILE="$HOME/roblox-rejoin.log"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CONF="${REJOIN_CONF:-$SCRIPT_DIR/rejoin.conf}"
[ -f "$CONF" ] && . "$CONF"

PIDFILE="$HOME/.roblox-rejoin.pid"
FLAG="$HOME/.roblox-rejoin.disc"     # cờ báo disconnect từ bộ theo dõi logcat
LOGCAT_PID=""

log() {
    local msg="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    echo "$msg"
    echo "$msg" >> "$LOG_FILE" 2>/dev/null
}

# ---- phát hiện root. Việc đọc tiến trình/foreground của app KHÁC trên
# Android bị chặn với tiến trình không phải root, nên root là cần thiết để
# giám sát đáng tin cậy. ----
ROOT=0
if command -v su >/dev/null 2>&1 && su -c "id -u" 2>/dev/null | grep -q '^0$'; then
    ROOT=1
fi

# Chạy một lệnh với quyền cao nhất có được.
run_priv() {
    if [ "$ROOT" = 1 ]; then
        su -c "$*"
    else
        sh -c "$*"
    fi
}

app_pid() {
    [ -n "$PACKAGE" ] || return 0
    run_priv "pidof $PACKAGE" 2>/dev/null
}

# Dòng ResumedActivity hiện tại (app đang hiển thị).
resumed_activity() {
    run_priv "dumpsys activity activities 2>/dev/null | grep -m1 -E 'ResumedActivity|mResumedActivity'" 2>/dev/null
}

app_is_foreground() {
    [ -n "$PACKAGE" ] || return 1
    resumed_activity | grep -q "$PACKAGE"
}

# Kiểm tra kết nối bằng cách mở TCP tới NET_CHECK (host:port). Dùng /dev/tcp
# của bash nên không phụ thuộc ping (ping hay bị chặn trên Android).
net_ok() {
    local h="${NET_CHECK%:*}" p="${NET_CHECK##*:}"
    timeout 3 bash -c "exec 3<>/dev/tcp/$h/$p" 2>/dev/null
}

wait_for_net() {
    local tries=0
    until net_ok; do
        tries=$((tries + 1))
        if [ "$tries" -ge "$NET_MAX_TRIES" ]; then
            log "mạng vẫn chưa lên sau $tries lần thử — vẫn thử mở app"
            return 0
        fi
        sleep 3
    done
}

# Force-stop app (và tùy chọn xóa cache) trước khi mở lại — "hard rejoin".
force_stop() {
    [ -n "$PACKAGE" ] || return 0
    log "force-stop $PACKAGE"
    run_priv "am force-stop $PACKAGE" >/dev/null 2>&1
    if [ "$CLEAR_CACHE" = 1 ]; then
        log "xóa cache $PACKAGE"
        run_priv "rm -rf /data/data/$PACKAGE/cache/* /data/data/$PACKAGE/app_webview/Default/Cache/*" >/dev/null 2>&1
    fi
}

# Chọn đích rồi mở app. Ưu tiên: PRIVATE_SERVER_LINK > DEEPLINK+PLACE_ID > launcher.
launch_app() {
    local url=""
    if [ -n "$PRIVATE_SERVER_LINK" ]; then
        url="$PRIVATE_SERVER_LINK"
    elif [ -n "$DEEPLINK" ] && [ -n "$PLACE_ID" ]; then
        url="${DEEPLINK//\{PLACE_ID\}/$PLACE_ID}"
    fi
    if [ -n "$url" ]; then
        log "mở: $url"
        run_priv "am start -a android.intent.action.VIEW -d '$url'" >/dev/null 2>&1
    elif [ -n "$PACKAGE" ]; then
        log "mở app bằng launcher: $PACKAGE"
        run_priv "monkey -p $PACKAGE -c android.intent.category.LAUNCHER 1" >/dev/null 2>&1
    else
        log "LỖI: chưa đặt PRIVATE_SERVER_LINK, hoặc PACKAGE + (DEEPLINK & PLACE_ID)"
        return 1
    fi
}

# Mở lại đầy đủ: hard-stop (nếu bật) rồi mở đích.
do_rejoin() {
    [ "$HARD_REJOIN" = 1 ] && { force_stop; sleep 1; }
    launch_app
}

start_logcat_watch() {
    [ "$WATCH_LOGCAT" = 1 ] || return 0
    if [ "$ROOT" != 1 ]; then
        log "WATCH_LOGCAT bật nhưng không có root — bỏ qua theo dõi logcat"
        return 0
    fi
    : > "$FLAG"
    run_priv "logcat -c" 2>/dev/null
    # Chạy nền: lọc các dòng disconnect, mỗi dòng khớp ghi vào file cờ.
    (
        run_priv "logcat" 2>/dev/null \
        | grep --line-buffered -iE "$DISCONNECT_REGEX" \
        | while IFS= read -r line; do
            echo "$line" >> "$FLAG"
        done
    ) &
    LOGCAT_PID=$!
    log "theo dõi logcat (pid $LOGCAT_PID)"
}

disconnect_flagged() {
    [ -s "$FLAG" ]
}

clear_flag() {
    : > "$FLAG" 2>/dev/null
}

cleanup() {
    [ -n "$LOGCAT_PID" ] && kill "$LOGCAT_PID" 2>/dev/null
    rm -f "$PIDFILE" 2>/dev/null
    log "đã dừng"
    exit 0
}

cmd_detect() {
    echo "== root =="
    [ "$ROOT" = 1 ] && echo "có root" || echo "KHÔNG root (giám sát sẽ không đáng tin — xem README)"
    echo
    echo "== các gói chứa 'roblox' =="
    run_priv "pm list packages 2>/dev/null" | grep -i roblox || echo "(không thấy; cần root để liệt kê gói của app khác)"
    echo
    echo "== app đang hiển thị (ResumedActivity) =="
    resumed_activity || echo "(không đọc được — cần root)"
}

# Ghi/đổi một khóa trong file config, giữ nguyên phần còn lại. Thuần bash nên
# giá trị chứa ký tự lạ (link có ? & =) vẫn an toàn.
set_conf() {
    local key="$1" val="$2" f="$CONF" tmp="$CONF.tmp.$$" found=0 line
    while IFS= read -r line || [ -n "$line" ]; do
        if [ "${line#"$key"=}" != "$line" ]; then
            printf '%s="%s"\n' "$key" "$val"; found=1
        else
            printf '%s\n' "$line"
        fi
    done < "$f" > "$tmp"
    [ "$found" = 0 ] && printf '%s="%s"\n' "$key" "$val" >> "$tmp"
    mv "$tmp" "$f"
}

# Nhập cấu hình từng bước (dễ hơn sửa file tay trên điện thoại).
cmd_setup() {
    echo "=== Thiết lập roblox-rejoin (Enter = giữ mặc định) ==="
    local ans
    read -r -p "Tên gói Roblox [${PACKAGE:-com.roblox.client}]: " ans
    [ -z "$ans" ] && ans="${PACKAGE:-com.roblox.client}"
    set_conf PACKAGE "$ans"

    echo
    echo "Đích rejoin:  1) Place ID (server công khai)   2) Private server (VIP) link"
    read -r -p "Chọn [1/2]: " ans
    if [ "$ans" = "2" ]; then
        read -r -p "Dán link VIP server: " ans
        set_conf PRIVATE_SERVER_LINK "$ans"
        set_conf PLACE_ID ""
    else
        read -r -p "Nhập Place ID (số): " ans
        set_conf PLACE_ID "$ans"
        set_conf PRIVATE_SERVER_LINK ""
    fi

    echo
    echo "Đã lưu vào $CONF:"
    grep -E '^(PACKAGE|PLACE_ID|PRIVATE_SERVER_LINK)=' "$CONF"
    echo
    echo "Chạy ngay: ./roblox-rejoin.sh run"
}

cmd_open() {
    wait_for_net
    launch_app
}

cmd_stop() {
    if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
        kill "$(cat "$PIDFILE")" 2>/dev/null
        echo "đã gửi tín hiệu dừng tới pid $(cat "$PIDFILE")"
    else
        # dự phòng: tìm theo tên script
        pkill -f "roblox-rejoin.sh run" 2>/dev/null && echo "đã dừng (theo tên)" || echo "không thấy tiến trình đang chạy"
    fi
    rm -f "$PIDFILE" 2>/dev/null
}

cmd_install_boot() {
    local boot="$HOME/.termux/boot"
    mkdir -p "$boot"
    cat > "$boot/roblox-rejoin.boot.sh" <<EOF
#!/data/data/com.termux/files/usr/bin/bash
# Tự chạy roblox-rejoin khi thiết bị khởi động (Termux:Boot).
termux-wake-lock 2>/dev/null
exec "$SCRIPT_DIR/roblox-rejoin.sh" run
EOF
    chmod 755 "$boot/roblox-rejoin.boot.sh"
    echo "đã tạo: $boot/roblox-rejoin.boot.sh"
    echo "Cần cài app Termux:Boot và mở nó 1 lần để kích hoạt."
}

cmd_run() {
    if [ -z "$PACKAGE" ]; then
        log "LỖI: PACKAGE trống. Chạy './roblox-rejoin.sh detect' rồi điền vào rejoin.conf"
        exit 1
    fi
    if [ -z "$PRIVATE_SERVER_LINK" ] && [ -z "$PLACE_ID" ]; then
        log "LƯU Ý: chưa có PRIVATE_SERVER_LINK lẫn PLACE_ID — chỉ mở app, không vào place/VIP cụ thể"
    fi
    if [ "$ROOT" != 1 ]; then
        log "CẢNH BÁO: không có root. Không đọc được tiến trình/foreground của Roblox,"
        log "nên chế độ giám sát sẽ không hoạt động đúng. Dùng 'open' để mở app, hoặc"
        log "cấp root. Xem phần hạn chế trong README."
    fi

    echo $$ > "$PIDFILE"
    trap cleanup INT TERM
    log "bắt đầu (root=$ROOT, pkg=$PACKAGE, target=${PRIVATE_SERVER_LINK:-place:${PLACE_ID:-none}})"

    start_logcat_watch

    local launched_at=0 now diff need reason
    # Nếu app chưa chạy thì mở ngay.
    if [ -z "$(app_pid)" ]; then
        wait_for_net; launch_app; launched_at=$(date +%s); clear_flag
    fi

    while true; do
        now=$(date +%s)
        diff=$((now - launched_at))
        need=0; reason=""

        if [ -z "$(app_pid)" ]; then
            need=1; reason="tiến trình Roblox đã chết"
        elif [ "$REQUIRE_FOREGROUND" = 1 ] && ! app_is_foreground; then
            need=1; reason="Roblox không còn ở foreground"
        elif disconnect_flagged; then
            need=1; reason="log báo mất kết nối"
        fi

        # Chỉ rejoin khi đã qua thời gian ân hạn sau lần mở gần nhất.
        if [ "$need" = 1 ] && [ "$diff" -ge "$LAUNCH_GRACE" ]; then
            log "phát hiện văng: $reason -> rejoin sau ${REJOIN_DELAY}s"
            wait_for_net
            sleep "$REJOIN_DELAY"
            clear_flag
            do_rejoin
            launched_at=$(date +%s)
        fi

        sleep "$CHECK_INTERVAL"
    done
}

case "${1:-run}" in
    run)          cmd_run ;;
    setup)        cmd_setup ;;
    open)         cmd_open ;;
    detect)       cmd_detect ;;
    stop)         cmd_stop ;;
    install-boot) cmd_install_boot ;;
    help|-h|--help)
        cat <<EOF
roblox-rejoin — giám sát & mở lại Roblox (Android/Termux), chạy cục bộ.

Lệnh:
  run            Giám sát và tự rejoin (mặc định).
  setup          Nhập cấu hình từng bước (dễ nhất, khỏi sửa file tay).
  open           Mở app Roblox một lần rồi thoát.
  detect         Dò root, liệt kê gói Roblox, xem app đang hiển thị.
  stop           Dừng tiến trình giám sát đang chạy.
  install-boot   Tạo script tự chạy khi khởi động (Termux:Boot).
  help           Hiện trợ giúp này.

Cấu hình: $CONF
EOF
        ;;
    *) echo "lệnh không hợp lệ: $1 (xem 'help')"; exit 2 ;;
esac
