#!/data/data/com.termux/files/usr/bin/bash
# roblox-rejoin — giám sát Roblox (hoặc nhiều app clone) trên Android/Termux và
# mở lại khi văng. Chạy cục bộ: không gửi dữ liệu đi đâu, không đụng cookie,
# không điều khiển từ xa. Mọi hành vi nằm trong file này.
#
# Dùng:  ./roblox-rejoin.sh [run|setup|open|detect|stop|install-boot|help]

# ---- mặc định (ghi đè bởi rejoin.conf) ----
PACKAGE=""
PACKAGES=""
LAUNCH_ACTIVITY=""
DEEPLINK="roblox://placeID={PLACE_ID}"
PLACE_ID=""
PRIVATE_SERVER_LINK=""
HARD_REJOIN=1
CLEAR_CACHE=0
CHECK_INTERVAL=10
REJOIN_DELAY=8
LAUNCH_GRACE=45
REQUIRE_FOREGROUND=1
REJOIN_EVERY=0
DELTA_AUTOEXEC="/storage/emulated/0/Delta/Autoexecute"
NOTIFY=1
NET_CHECK=8.8.8.8:53
NET_MAX_TRIES=40
WATCH_LOGCAT=1
DISCONNECT_REGEX="disconnect|lost connection|kicked|DisconnectReason"
LOG_FILE="$HOME/roblox-rejoin.log"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CONF="${REJOIN_CONF:-$SCRIPT_DIR/rejoin.conf}"
# rejoin.conf nằm ngoài git (xem .gitignore) để pull không ghi đè cấu hình của
# bạn. Bản mới (clone lần đầu) chưa có -> tạo từ rejoin.conf.example.
[ ! -f "$CONF" ] && [ -f "$SCRIPT_DIR/rejoin.conf.example" ] && cp "$SCRIPT_DIR/rejoin.conf.example" "$CONF"
[ -f "$CONF" ] && . "$CONF"

PIDFILE="$HOME/.roblox-rejoin.pid"
declare -A WATCH   # WATCH[gói] = PID của clone mà logcat đang theo dõi

log() {
    local msg="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    echo "$msg"
    echo "$msg" >> "$LOG_FILE" 2>/dev/null
}

# Bảng trạng thái trên thanh thông báo (cần: pkg install termux-api + app Termux:API).
# Thiếu thì tự bỏ qua, không lỗi.
notify() {
    [ "${NOTIFY:-1}" = 1 ] || return 0
    command -v termux-notification >/dev/null 2>&1 || return 0
    termux-notification --id roblox-rejoin --title "roblox-rejoin — đang chạy" \
        --content "$1" --ongoing --alert-once >/dev/null 2>&1
}
notify_remove() {
    command -v termux-notification-remove >/dev/null 2>&1 \
        && termux-notification-remove roblox-rejoin >/dev/null 2>&1
}

# ---- root. Android chặn tiến trình thường đọc trạng thái app khác và không cho
# force-stop, nên cần root để giám sát đáng tin. ----
ROOT=0
if command -v su >/dev/null 2>&1 && su -c "id -u" 2>/dev/null | grep -q '^0$'; then
    ROOT=1
fi

run_priv() {
    if [ "$ROOT" = 1 ]; then su -c "$*"; else sh -c "$*"; fi
}

# Danh sách gói cần quản: PACKAGES nếu có, không thì PACKAGE.
pkg_list() {
    if [ -n "$PACKAGES" ]; then echo "$PACKAGES"; else echo "$PACKAGE"; fi
}

pkg_pid() {
    [ -n "$1" ] || return 0
    run_priv "pidof $1" 2>/dev/null
}

resumed_activity() {
    run_priv "dumpsys activity activities 2>/dev/null | grep -m1 -E 'ResumedActivity|mResumedActivity'" 2>/dev/null
}

# URL đích: PRIVATE_SERVER_LINK > DEEPLINK+PLACE_ID > (rỗng -> launcher).
target_url() {
    if [ -n "$PRIVATE_SERVER_LINK" ]; then
        printf '%s' "$PRIVATE_SERVER_LINK"
    elif [ -n "$DEEPLINK" ] && [ -n "$PLACE_ID" ]; then
        printf '%s' "${DEEPLINK//\{PLACE_ID\}/$PLACE_ID}"
    fi
}

# Mở một gói cụ thể vào đích.
#  - LAUNCH_ACTIVITY đặt: gọi đích danh component (pkg/activity). Bắt buộc cho
#    app clone, vì -p bị bỏ qua và link luôn bị đẩy về clone mặc định.
#  - không đặt: dùng -p (đủ cho Roblox gốc, 1 app).
#  - không có đích: mở bằng launcher.
launch_pkg() {
    local pkg="$1" url; url="$(target_url)"
    if [ -n "$url" ] && [ -n "$LAUNCH_ACTIVITY" ]; then
        log "mở [$pkg/$LAUNCH_ACTIVITY] -> $url"
        run_priv "am start -n $pkg/$LAUNCH_ACTIVITY -a android.intent.action.VIEW -d '$url'" >/dev/null 2>&1
    elif [ -n "$url" ]; then
        log "mở [$pkg] (-p): $url"
        run_priv "am start -a android.intent.action.VIEW -d '$url' -p $pkg" >/dev/null 2>&1
    else
        log "mở [$pkg] bằng launcher"
        run_priv "monkey -p $pkg -c android.intent.category.LAUNCHER 1" >/dev/null 2>&1
    fi
}

force_stop_pkg() {
    local pkg="$1"
    log "force-stop [$pkg]"
    run_priv "am force-stop $pkg" >/dev/null 2>&1
    if [ "$CLEAR_CACHE" = 1 ]; then
        run_priv "rm -rf /data/data/$pkg/cache/* /data/data/$pkg/app_webview/Default/Cache/*" >/dev/null 2>&1
    fi
}

net_ok() {
    local h="${NET_CHECK%:*}" p="${NET_CHECK##*:}"
    timeout 3 bash -c "exec 3<>/dev/tcp/$h/$p" 2>/dev/null
}

wait_for_net() {
    local tries=0
    until net_ok; do
        tries=$((tries + 1))
        [ "$tries" -ge "$NET_MAX_TRIES" ] && { log "mạng chưa lên sau $tries lần — vẫn thử"; return 0; }
        sleep 3
    done
}

# File cờ "mất kết nối" cho từng gói.
pkg_flag() { printf '%s/.rrej.%s' "$HOME" "$(printf '%s' "$1" | tr -c 'a-zA-Z0-9' '_')"; }

# Bật/giữ logcat theo dõi ĐÚNG pid hiện tại của clone. Đọc log của chính Roblox
# để bắt disconnect — KHÔNG inject gì vào app. PID đổi -> dựng lại watcher.
ensure_watch() {
    local pkg="$1" pid="$2" f; f="$(pkg_flag "$pkg")"
    { [ "$WATCH_LOGCAT" = 1 ] && [ "$ROOT" = 1 ]; } || return 0
    [ "${WATCH[$pkg]}" = "$pid" ] && return 0
    [ -n "${WATCH[$pkg]}" ] && run_priv "pkill -f 'logcat --pid=${WATCH[$pkg]}'" 2>/dev/null
    : > "$f"
    ( run_priv "logcat --pid=$pid" 2>/dev/null \
        | grep --line-buffered -iE "$DISCONNECT_REGEX" >> "$f" ) &
    WATCH[$pkg]="$pid"
}

# Dọn watcher + cờ của 1 gói (trước khi rejoin).
reset_watch() {
    local pkg="$1"
    [ -n "${WATCH[$pkg]}" ] && run_priv "pkill -f 'logcat --pid=${WATCH[$pkg]}'" 2>/dev/null
    WATCH[$pkg]=""
    : > "$(pkg_flag "$pkg")" 2>/dev/null
}

disconnected() { [ -s "$(pkg_flag "$1")" ]; }

cleanup() {
    run_priv "pkill -f 'logcat --pid='" 2>/dev/null
    rm -f "$PIDFILE" 2>/dev/null
    notify_remove
    log "đã dừng"
    exit 0
}

# ---- lệnh ----

cmd_detect() {
    echo "== root =="
    [ "$ROOT" = 1 ] && echo "có root" || echo "KHÔNG root (giám sát sẽ không đáng tin — xem README)"
    echo
    echo "== gói đã cấu hình =="
    echo "PACKAGE=$PACKAGE   PACKAGES=$PACKAGES"
    echo
    echo "== các gói nhận link roblox / clone =="
    run_priv "pm list packages -3 2>/dev/null" | grep -iE 'roblox|vip\.|delta|clone' || echo "(không thấy; cần root, hoặc chưa cài)"
    echo
    echo "== app đang hiển thị (ResumedActivity) =="
    resumed_activity || echo "(không đọc được — cần root)"
}

# Ghi/đổi một khóa trong config, giữ nguyên phần còn lại. Thuần bash nên giá trị
# chứa ký tự lạ (link có ? & =) vẫn an toàn.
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

cmd_setup() {
    echo "=== Thiết lập roblox-rejoin (Enter = giữ mặc định) ==="
    local ans
    read -r -p "Tên gói Roblox (cách nhau dấu cách nếu nhiều clone) [${PACKAGES:-${PACKAGE:-com.roblox.client}}]: " ans
    [ -z "$ans" ] && ans="${PACKAGES:-${PACKAGE:-com.roblox.client}}"
    case "$ans" in
        *" "*)
            set_conf PACKAGES "$ans"; set_conf PACKAGE ""
            local act
            read -r -p "Component mở clone [com.roblox.client.ActivityProtocolLaunch]: " act
            [ -z "$act" ] && act="com.roblox.client.ActivityProtocolLaunch"
            set_conf LAUNCH_ACTIVITY "$act"
            ;;
        *)     set_conf PACKAGE "$ans"; set_conf PACKAGES ""; set_conf LAUNCH_ACTIVITY "" ;;
    esac

    echo
    echo "Đích rejoin:  1) Place ID (server công khai)   2) Private server (VIP) link"
    read -r -p "Chọn [1/2]: " ans
    if [ "$ans" = "2" ]; then
        read -r -p "Dán link VIP server: " ans
        set_conf PRIVATE_SERVER_LINK "$ans"; set_conf PLACE_ID ""
    else
        read -r -p "Nhập Place ID (số): " ans
        set_conf PLACE_ID "$ans"; set_conf PRIVATE_SERVER_LINK ""
    fi

    echo
    echo "Đã lưu vào $CONF:"
    grep -E '^(PACKAGE|PACKAGES|LAUNCH_ACTIVITY|PLACE_ID|PRIVATE_SERVER_LINK)=' "$CONF"
    echo
    echo "Chạy ngay: ./roblox-rejoin.sh run"
}

cmd_open() {
    wait_for_net
    local pkg
    for pkg in $(pkg_list); do
        [ -z "$pkg" ] && continue
        # HARD_REJOIN: tắt hẳn rồi mở lại -> ép vào game kể cả khi app đang đứng ở
        # Home (mở đè lên app đang chạy chỉ đưa ra trước, không nhảy vào server).
        [ "$HARD_REJOIN" = 1 ] && { force_stop_pkg "$pkg"; sleep 1; }
        launch_pkg "$pkg"; sleep 2
    done
}

cmd_stop() {
    local n=0
    if [ -f "$PIDFILE" ]; then
        kill "$(cat "$PIDFILE")" 2>/dev/null && n=1
        rm -f "$PIDFILE" 2>/dev/null
    fi
    # Dọn sạch mọi bản còn sót (phòng khi lỡ chạy nhiều lần).
    pkill -f "roblox-rejoin.sh run" 2>/dev/null && n=1
    [ "$n" = 1 ] && echo "đã dừng rejoiner" || echo "không thấy tiến trình đang chạy"
}

# Chép autorejoin.lua vào thư mục autoexec của Delta -> vào game là tự chạy, khỏi
# dán tay (kiểu QH). Cần root để ghi vào bộ nhớ chung. Nhiều clone dùng chung 1
# thư mục Delta nên chỉ cần chép 1 lần.
cmd_install_lua() {
    local dir="${DELTA_AUTOEXEC:-/storage/emulated/0/Delta/Autoexecute}"
    local src="$SCRIPT_DIR/autorejoin.lua"
    [ -f "$src" ] || { echo "LỖI: không thấy $src (chạy trong thư mục repo)"; exit 1; }
    run_priv "mkdir -p '$dir'" 2>/dev/null
    if run_priv "cp '$src' '$dir/autorejoin.lua'" 2>/dev/null; then
        run_priv "chmod 644 '$dir/autorejoin.lua'" 2>/dev/null
        echo "đã chép autorejoin.lua -> $dir"
        echo "Delta vào game sẽ tự chạy. Vào lại game (hoặc rejoin) để kích hoạt."
        run_priv "ls -l '$dir'" 2>/dev/null
    else
        echo "LỖI: không ghi được vào $dir"
        echo "Kiểm tra thư mục autoexec của executor:"
        echo "  su -c \"find /storage/emulated/0 /data/data -type d -iname 'Autoexec*' 2>/dev/null\""
        echo "rồi đặt DELTA_AUTOEXEC trong rejoin.conf cho đúng."
    fi
}

cmd_install_boot() {
    local boot="$HOME/.termux/boot"
    mkdir -p "$boot"
    cat > "$boot/roblox-rejoin.boot.sh" <<EOF
#!/data/data/com.termux/files/usr/bin/bash
termux-wake-lock 2>/dev/null
exec "$SCRIPT_DIR/roblox-rejoin.sh" run
EOF
    chmod 755 "$boot/roblox-rejoin.boot.sh"
    echo "đã tạo: $boot/roblox-rejoin.boot.sh"
    echo "Cần cài app Termux:Boot và mở nó 1 lần để kích hoạt."
}

cmd_run() {
    local pkgs; pkgs="$(pkg_list)"
    [ -z "$pkgs" ] && { log "LỖI: chưa đặt PACKAGE/PACKAGES. Chạy 'setup' hoặc sửa rejoin.conf"; exit 1; }
    if [ -z "$PRIVATE_SERVER_LINK" ] && [ -z "$PLACE_ID" ]; then
        log "LƯU Ý: chưa có đích (PLACE_ID/PRIVATE_SERVER_LINK) — chỉ mở app, không vào place/VIP cụ thể"
    fi
    [ "$ROOT" != 1 ] && log "CẢNH BÁO: không root — không đọc được tiến trình app, giám sát sẽ không chạy đúng (xem README)"

    # Chống chạy trùng: nếu đã có 1 bản sống thì thoát, tránh nhiều bản đánh nhau.
    if [ -f "$PIDFILE" ]; then
        local old; old="$(cat "$PIDFILE" 2>/dev/null)"
        if [ -n "$old" ] && [ "$old" != "$$" ] && kill -0 "$old" 2>/dev/null; then
            log "đã có 1 bản đang chạy (pid $old). Dừng trước: ./roblox-rejoin.sh stop"
            exit 1
        fi
    fi

    echo $$ > "$PIDFILE"
    trap cleanup INT TERM

    local multi=0
    [ "$(echo "$pkgs" | wc -w)" -gt 1 ] && multi=1
    log "bắt đầu (root=$ROOT, multi=$multi, pkgs=$pkgs, target=${PRIVATE_SERVER_LINK:-place:${PLACE_ID:-none}})"

    declare -A LAST
    local pkg now diff need reason last_periodic pid rejoins=0
    notify "canh: $pkgs • bắt đầu $(date +%H:%M:%S)"

    # Mở lần đầu: HARD_REJOIN -> tắt hẳn + mở lại từng clone để CHẮC CHẮN vào game
    # (clone đứng ở Home vẫn "sống"; nếu chỉ kiểm tiến trình sẽ bỏ sót, không vào).
    for pkg in $pkgs; do
        wait_for_net
        if [ "$HARD_REJOIN" = 1 ]; then
            force_stop_pkg "$pkg"; sleep 1; launch_pkg "$pkg"; sleep 2
        elif [ -z "$(pkg_pid "$pkg")" ]; then
            launch_pkg "$pkg"; sleep 2
        fi
        LAST[$pkg]=$(date +%s)
    done

    last_periodic=$(date +%s)
    while true; do
        for pkg in $pkgs; do
            now=$(date +%s); diff=$((now - ${LAST[$pkg]:-0}))
            pid="$(pkg_pid "$pkg")"
            need=0; reason=""
            if [ -z "$pid" ]; then
                need=1; reason="tiến trình chết"
            else
                ensure_watch "$pkg" "$pid"
                if disconnected "$pkg"; then
                    need=1; reason="log Roblox báo mất kết nối"
                elif [ "$multi" = 0 ] && [ "$REQUIRE_FOREGROUND" = 1 ] && ! resumed_activity | grep -q "$pkg"; then
                    need=1; reason="không ở foreground"
                fi
            fi
            if [ "$need" = 1 ] && [ "$diff" -ge "$LAUNCH_GRACE" ]; then
                log "rejoin [$pkg]: $reason (sau ${REJOIN_DELAY}s)"
                wait_for_net
                sleep "$REJOIN_DELAY"
                reset_watch "$pkg"
                [ "$HARD_REJOIN" = 1 ] && { force_stop_pkg "$pkg"; sleep 1; }
                launch_pkg "$pkg"
                LAST[$pkg]=$(date +%s)
                rejoins=$((rejoins + 1))
                notify "rejoin $rejoins lần • [$pkg] • $(date +%H:%M:%S)"
            fi
        done

        # Ép rejoin định kỳ: kể cả clone còn sống nhưng đã trôi về Home.
        if [ "${REJOIN_EVERY:-0}" -gt 0 ] && [ $(( $(date +%s) - last_periodic )) -ge "$REJOIN_EVERY" ]; then
            log "ép rejoin định kỳ tất cả clone (mỗi ${REJOIN_EVERY}s)"
            for pkg in $pkgs; do
                wait_for_net
                force_stop_pkg "$pkg"; sleep 1; launch_pkg "$pkg"; sleep 2
                LAST[$pkg]=$(date +%s)
            done
            last_periodic=$(date +%s)
        fi

        notify "canh: $pkgs • rejoin $rejoins lần • $(date +%H:%M:%S)"
        sleep "$CHECK_INTERVAL"
    done
}

case "${1:-run}" in
    run)          cmd_run ;;
    setup)        cmd_setup ;;
    open)         cmd_open ;;
    detect)       cmd_detect ;;
    stop)         cmd_stop ;;
    install-lua)  cmd_install_lua ;;
    install-boot) cmd_install_boot ;;
    help|-h|--help)
        cat <<EOF
roblox-rejoin — giám sát & mở lại Roblox (Android/Termux), chạy cục bộ.
Hỗ trợ nhiều app clone cùng lúc (PACKAGES="gói1 gói2").

Lệnh:
  run            Giám sát và tự rejoin (mặc định).
  setup          Nhập cấu hình từng bước (dễ nhất, khỏi sửa file tay).
  open           Mở (tất cả) app một lần rồi thoát.
  detect         Dò root, liệt kê gói/clone, xem app đang hiển thị.
  stop           Dừng tiến trình giám sát đang chạy.
  install-lua    Chép autorejoin.lua vào autoexec Delta -> vào game tự rejoin.
  install-boot   Tạo script tự chạy khi khởi động (Termux:Boot).
  help           Hiện trợ giúp này.

Cấu hình: $CONF
EOF
        ;;
    *) echo "lệnh không hợp lệ: $1 (xem 'help')"; exit 2 ;;
esac
