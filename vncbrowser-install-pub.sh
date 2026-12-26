#!/bin/bash
# ============================================================
# vncbrowser-install.sh v1.5-pub (2026-12-26) — 公开版(占位符已脱敏)
# 常驻浏览器一键安装: TigerVNC(:1) + xfce + Chrome自启 + noVNC + nginx门
# 用法:
#   bash vncbrowser-install.sh                ← 一键向导:自动扫描域名,选个编号就行
#   bash vncbrowser-install.sh -d 域名 [-c 配置] [-u 用户]   ← 静默模式(自动化用)
#   裸机(没装文件柜) → 向导会打印 CF 解析步骤(含灰云提醒)和两条路线
#   带着新解析的域名重跑 -d → 自动装 nginx+建站+签证书,一路到底
# 多台真实服务器实测修复:
#   v1.1 ①启动前清场占锁 Chrome(孤儿→SingletonLock 静默顶死新Chrome)
#        ②Chrome 主进程验证口径 ^/usr/bin/google-chrome(wrapper exec -a 保留原名)
#   v1.2 ③裸跑进交互向导:扫 nginx 全部 443 域名+配置,编号选择;用户自动探测
#   v1.5 ⑤第一层门复用改为显式编号选门(列出各门内账号名) — v1.4 自动抓第一个 htpasswd 文件导致误用文件柜门(实测事故:各机文件柜用户名可能不同)
#   v1.4 ⑥第一层门不再默认复用 — 向导现场输入账号密码
#   v1.3 ④裸机模式:扫不到域名→打印 CF 加解析+灰云提醒+文件柜/直装两路线;
#        -d 域名不在 nginx → 自动装 nginx、建 80 站点、certbot 签证书再继续
#
# 产物:
#   入口 URL: https://<域名>/novnc/vnc.html?path=novnc/websockify&autoconnect=true
#   双层门: nginx basic auth + VNC 密码(安装完成时打印)
#   服务: vncbrowser.service(Xvnc+桌面+Chrome) / novnc-web.service(websockify 6080)
#
# 卸载:
#   systemctl disable --now vncbrowser novnc-web
#   rm -f /etc/systemd/system/{vncbrowser,novnc-web}.service /usr/local/bin/vncbrowser-start.sh
#   (nginx /novnc/ 块按标记手动删, profile 不动)
# ============================================================
set -euo pipefail

DOMAIN="" ; CONF="" ; VUSER="vncuser" ; AUTH_FILE=""
while getopts "d:c:u:a:h" o; do case "$o" in
  d) DOMAIN="$OPTARG" ;; c) CONF="$OPTARG" ;; u) VUSER="$OPTARG" ;; a) AUTH_FILE="$OPTARG" ;;
  h) grep '^#' "$0" | head -25; exit 0 ;; *) echo "参数见 -h"; exit 1 ;;
esac done
[ "$(id -u)" = "0" ] || { echo "⛔ 必须 root 跑"; exit 1; }

echo "═══ vncbrowser 常驻浏览器安装 (v1.3) ═══"

# ── 裸机引导提示(扫不到域名时打印) ──
fresh_guidance() {
  local IP=$(curl -s -m 8 https://api.ipify.org 2>/dev/null || echo 查询失败)
  echo ""
  echo "═══ 裸机模式:本机 nginx 还没有可用的 443 域名 ═══"
  echo "  本机公网 IP: $IP"
  echo ""
  echo "  第一步 · 去 Cloudflare 给本机解析一个域名:"
  echo "    CF 控制台 → your-domain.com → DNS → 添加记录"
  echo "      类型 A | 名称 自定(如 nb1) | 内容 $IP"
  echo "      ⚠ 保存后把代理状态点成「仅 DNS」(灰色小云朵) — 否则证书签发会失败"
  echo "    等 1-2 分钟生效(dig +short nb1.your-domain.com 应回显本机 IP)"
  echo ""
  echo "  第二步 · 二选一:"
  echo "    A) 推荐: 先装文件柜(自带域名+证书+门禁),装完重跑本脚本会自动认出新域名"
  echo "       scp root@filecabinet-setup.sh  # ← 你的文件柜安装器路径 /tmp/"
  echo "       bash /tmp/filecabinet-setup-public.sh"
  echo "    B) 只装常驻浏览器: 解析好后重跑  bash $0 -d nb1.your-domain.com"
  echo "       (脚本自动建 nginx 站点+签 Let's Encrypt 证书,再继续安装)"
}

# ── 向导: 未传 -d 时自动扫描 nginx 域名 ──
if [ "$DOMAIN" = "" ]; then
  echo "── 未指定域名,进入向导模式 ──"
  DOMS=(); CONFS=()
  for F in $(find /etc/nginx/sites-available /etc/nginx/conf.d -maxdepth 1 -type f 2>/dev/null); do
    grep -qE "^[[:space:]]*listen 443" "$F" 2>/dev/null || continue
    for D in $(grep -hoE "server_name\s+[^;]+" "$F" | sed 's/server_name\s*//' | tr ' ' '\n' | grep -vE '^(_|\*|\[\])?$' | sort -u); do
      DOMS+=("$D"); CONFS+=("$F")
    done
  done
  [ ${#DOMS[@]} -eq 0 ] && { fresh_guidance; exit 1; }
  echo ""
  echo "═══ 这台机的域名(自动扫描) ═══"
  for i in "${!DOMS[@]}"; do printf "  %d) %-28s (配置: %s)\n" $((i+1)) "${DOMS[$i]}" "${CONFS[$i]}"; done
  printf "选择编号 [1]: "; read -r N; N=${N:-1}
  case "$N" in ''|*[!0-9]*) echo "⛔ 无效编号"; exit 1 ;; esac
  [ "$N" -ge 1 ] && [ "$N" -le ${#DOMS[@]} ] || { echo "⛔ 编号超范围"; exit 1; }
  DOMAIN="${DOMS[$((N-1))]}"; CONF="${CONFS[$((N-1))]}"
  echo "→ 已选: $DOMAIN (配置 $CONF)"
fi

# ── 用户探测: 默认 vncuser,不存在则列候选 ──
if ! id "$VUSER" >/dev/null 2>&1; then
  CANDS=()
  for D in /home/*; do
    U=$(basename "$D")
    [ "$(stat -c %u "$D" 2>/dev/null)" -ge 1000 ] 2>/dev/null && CANDS+=("$U")
  done
  if [ ${#CANDS[@]} -eq 0 ]; then echo "⛔ 无 vncuser 也无候选用户,请 $0 -u 用户名"; exit 1; fi
  echo ""
  echo "═══ 装到哪个用户(浏览器 profile 所在) ═══"
  for i in "${!CANDS[@]}"; do printf "  %d) %s\n" $((i+1)) "${CANDS[$i]}"; done
  printf "选择编号 [1]: "; read -r N; N=${N:-1}
  case "$N" in ''|*[!0-9]*) echo "⛔ 无效编号"; exit 1 ;; esac
  [ "$N" -ge 1 ] && [ "$N" -le ${#CANDS[@]} ] || { echo "⛔ 编号超范围"; exit 1; }
  VUSER="${CANDS[$((N-1))]}"
  echo "→ 已选用户: $VUSER"
fi

id "$VUSER" >/dev/null 2>&1 || { echo "⛔ 用户不存在: $VUSER"; exit 1; }

# ── v1.3 裸机引导: -d 指定的域名不在本机 nginx → 自动建站+签证书 ──
if [ "$DOMAIN" != "" ] && ! grep -qs "$DOMAIN" /etc/nginx/sites-available/* /etc/nginx/conf.d/* 2>/dev/null; then
  echo "── $DOMAIN 尚未在本机 nginx → 裸机引导模式 ──"
  command -v nginx >/dev/null || { DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nginx >/dev/null; echo "  nginx 安装 ✓"; }
  LOCAL_IP=$(curl -s -m 8 https://api.ipify.org 2>/dev/null || echo 未知)
  RESOLVED=$(getent hosts "$DOMAIN" 2>/dev/null | awk '{print $1}' | head -1)
  echo "  本机 IP: $LOCAL_IP | $DOMAIN 解析到: ${RESOLVED:-未解析}"
  if [ "$RESOLVED" != "$LOCAL_IP" ]; then
    echo "  ⚠ 解析≠本机 IP:若是 104.x/172.6x/188.114.x 等段 = CF 小云朵没点灰,证书大概率签不出来"
    printf "  仍要继续? [y/N]: "; read -r Y; [ "$Y" = "y" ] || exit 1
  fi
  cat > /etc/nginx/sites-available/vncbrowser-web <<NG
server {
    listen 80;
    server_name $DOMAIN;
    location ^~ /.well-known/acme-challenge/ { root /var/www/html; }
    location / { return 301 https://\$host\$request_uri; }
}
NG
  ln -sf /etc/nginx/sites-available/vncbrowser-web /etc/nginx/sites-enabled/vncbrowser-web
  nginx -t >/dev/null 2>&1 && systemctl reload nginx || { echo "⛔ nginx -t 失败"; exit 1; }
  if [ ! -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq certbot python3-certbot-nginx >/dev/null
    certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos -m "admin@${DOMAIN#*.}" --redirect || {
      echo "⛔ 证书签发失败。三查: ①CF 解析加了没(指向 $LOCAL_IP) ②小云朵点了灰没 ③本机 80/443 出入站放行没(OCI 安全列表)"
      exit 1; }
  fi
  grep -qE "^[[:space:]]*listen 443" /etc/nginx/sites-available/vncbrowser-web || { echo "⛔ 证书 OK 但 443 块未生成,重跑一次"; exit 1; }
  CONF="/etc/nginx/sites-available/vncbrowser-web"
  echo "  裸机引导 ✓ ($DOMAIN 站点+证书就绪)"
elif [ "$CONF" = "" ]; then
  CONF="/etc/nginx/sites-available/personal-vault"
  [ -f "$CONF" ] || CONF=$(grep -ls "$DOMAIN" /etc/nginx/sites-available/* /etc/nginx/conf.d/* 2>/dev/null | head -1)
  [ -f "$CONF" ] || { echo "⛔ 找不到含 $DOMAIN 的 nginx 配置"; exit 1; }
  echo "→ nginx 配置: $CONF"
fi
command -v nginx >/dev/null || { echo "⛔ 本机无 nginx"; exit 1; }
# 端口占用检查
for P in 5901 6080; do
  ss -tln | grep -q ":$P " && { echo "⛔ 端口 $P 已被占用,先腾口"; exit 1; }
done

echo "═══ [1/7] 装三件套 ═══"
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
  tigervnc-standalone-server novnc websockify dbus-x11 xfce4 >/dev/null
command -v Xvnc >/dev/null && echo "  Xvnc + noVNC + websockify ✓"
command -v google-chrome >/dev/null || echo "  ⚠ 本机无 google-chrome,将跳过浏览器自启(只装桌面)"

echo "═══ [2/7] VNC 密码 ═══"
VP=$(openssl rand -hex 5)
su - "$VUSER" -c "mkdir -p ~/.vnc && printf '%s' '$VP' | tigervncpasswd -f > ~/.vnc/passwd && chmod 600 ~/.vnc/passwd"
echo "  /home/$VUSER/.vnc/passwd ✓ (VNC密码: $VP)"

echo "═══ [3/7] xstartup (桌面+Chrome自启) ═══"
CHROME_LINE=""
command -v google-chrome >/dev/null && CHROME_LINE="(sleep 4; export DISPLAY=:1; /usr/bin/google-chrome --no-first-run --disable-session-crashed-bubble --disable-crash-reporter --start-maximized --password-store=basic >/tmp/chrome-vnc.log 2>&1) &"
cat > "/home/$VUSER/.vnc/xstartup" <<XS
#!/bin/sh
unset SESSION_MANAGER
unset DBUS_SESSION_BUS_ADDRESS
export XDG_SESSION_TYPE=x11
xset s off -dpms 2>/dev/null
$CHROME_LINE
exec dbus-launch --exit-with-session startxfce4
XS
chown "$VUSER:$VUSER" "/home/$VUSER/.vnc/xstartup" && chmod 700 "/home/$VUSER/.vnc/xstartup"
echo "  xstartup ✓"

echo "═══ [4/7] systemd 双服务 ═══"
cat > /usr/local/bin/vncbrowser-start.sh <<'SH'
#!/bin/bash
export HOME=/home/HOMEDIR
# v1.1: 启动前清场 — 孤儿/旧会话 Chrome 占 profile SingletonLock 会让新 Chrome 静默败退(.166 实测)
pkill -u HOMEDIR -f "/opt/google/chrome/chrome" 2>/dev/null
pkill -u HOMEDIR -f "/usr/bin/google-chrome" 2>/dev/null
sleep 1
rm -f /home/HOMEDIR/.config/google-chrome/SingletonLock
/usr/bin/Xvnc :1 -localhost yes -SecurityTypes VncAuth -PasswordFile /home/HOMEDIR/.vnc/passwd -geometry 1600x900 -depth 24 &
XPID=$!
sleep 2
export DISPLAY=:1
/bin/sh /home/HOMEDIR/.vnc/xstartup &
wait $XPID
SH
sed -i "s/HOMEDIR/$VUSER/g" /usr/local/bin/vncbrowser-start.sh && chmod 755 /usr/local/bin/vncbrowser-start.sh
# 坑①: 裸 Xvnc 1.13.x 不认 -FixedDesktopSizes(那是 wrapper 的选项),永不添加
cat > /etc/systemd/system/vncbrowser.service <<SV
[Unit]
Description=Persistent VNC browser (xfce + chrome on :1)
After=network.target
[Service]
Type=simple
User=$VUSER
Group=$VUSER
ExecStart=/usr/local/bin/vncbrowser-start.sh
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
SV
cat > /etc/systemd/system/novnc-web.service <<'NV'
[Unit]
Description=noVNC web gateway (6080 -> 5901)
After=network.target vncbrowser.service
[Service]
Type=simple
ExecStart=/usr/bin/websockify --web /usr/share/novnc 127.0.0.1:6080 127.0.0.1:5901
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
NV
systemctl daemon-reload
echo "  vncbrowser + novnc-web 单元 ✓"

echo "═══ [5/7] basic auth 门(第一层,可自定账号密码) ═══"
if [ "$AUTH_FILE" = "" ]; then
  # v1.5: 复用必须显式选门(列出每个门里的用户名),绝不自动抓第一个文件
  mapfile -t DOORS < <(ls /etc/nginx/htpasswd* 2>/dev/null)
  if [ ${#DOORS[@]} -gt 0 ]; then
    echo "  现有门(括号内=该门里的账号名):"
    for i in "${!DOORS[@]}"; do
      USERS=$(awk -F: '{printf "%s ", $1}' "${DOORS[$i]}" 2>/dev/null)
      printf "    %d) %-40s (账号: %s)\n" $((i+1)) "$(basename "${DOORS[$i]}")" "${USERS:-?}"
    done
    echo ""
    printf "  直接回车=新建独立门(推荐) | 复用请输入编号: "
    read -r PICK
    if [ "$PICK" != "" ] && [ "$PICK" = "$(echo "$PICK" | sed 's/[^0-9]//g')" ] && [ "$PICK" -ge 1 ] 2>/dev/null && [ "$PICK" -le ${#DOORS[@]} ] 2>/dev/null; then
      AUTH_FILE="${DOORS[$((PICK-1))]}"
      DOOR_USERS=$(awk -F: '{printf "%s ", $1}' "$AUTH_FILE" 2>/dev/null)
      echo "  → 复用 $AUTH_FILE (账号: $DOOR_USERS — 用这些账号登录,不是 vncuser!)"
    fi
  fi
  if [ "$AUTH_FILE" = "" ]; then
    printf "  basic auth 用户名 [vncuser]: "; read -r BAU; BAU=${BAU:-vncuser}
    while :; do
      printf "  basic auth 密码 (输入不回显): "; read -rs BAP; echo ""
      [ ${#BAP} -ge 6 ] && break
      echo "    ⚠ 至少 6 位,重输"
    done
    AUTH_FILE=/etc/nginx/htpasswd-vncbrowser
    printf '%s:%s\n' "$BAU" "$(openssl passwd -apr1 "$BAP")" > "$AUTH_FILE"
    chmod 644 "$AUTH_FILE"
    echo "  → 新建 $AUTH_FILE (账号 $BAU)"
  fi
else
  [ -f "$AUTH_FILE" ] || { echo "⛔ 指定的门文件不存在: $AUTH_FILE"; exit 1; }
  echo "  使用指定门: $AUTH_FILE"
fi

echo "═══ [6/7] nginx /novnc/ 挂载(443块·带回滚) ═══"
python3 - "$CONF" "$AUTH_FILE" <<'PY'
import sys, shutil, subprocess
fp, af = sys.argv[1], sys.argv[2]
MARK = '# --- vncbrowser noVNC (auto) ---'
s = open(fp).read()
if MARK in s:
    print('  已存在,跳过插入'); raise SystemExit
BLOCK = f'''    {MARK}
    location /novnc/ {{
        auth_basic "vncbrowser";
        auth_basic_user_file {af};
        proxy_pass http://127.0.0.1:6080/;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }}
'''
shutil.copy(fp, fp + '.bak-vnc')
# 坑②: 必须插进 listen 443 的 server 块(80块是重定向),锚=该块第一个 location
starts = [i for i in range(len(s)) if s.startswith('server {', i)]
target = None
for i in starts:
    seg = s[i:s.find('server {', i+1) if s.find('server {', i+1) > 0 else len(s)]
    if 'listen 443' in seg: target = i
assert target is not None, '⛔ 配置里没有 listen 443 的 server 块'
j = s.find('    location ', target)
assert j > 0, '⛔ 443 块内找不到 location 锚'
s = s[:j] + BLOCK + s[j:]
open(fp, 'w').write(s)
r = subprocess.run(['nginx', '-t'], capture_output=True, text=True)
if r.returncode != 0:
    shutil.copy(fp + '.bak-vnc', fp)
    print('  ⛔ nginx -t 失败,已回滚:', r.stderr[-200:]); raise SystemExit(1)
print('  插入 443 块 ✓ (备份: ' + fp + '.bak-vnc)')
PY
nginx -t >/dev/null 2>&1 && systemctl reload nginx && echo "  nginx reload ✓"

echo "═══ [7/7] 启动+验收 ═══"
systemctl enable --now vncbrowser novnc-web >/dev/null 2>&1 || echo "  ⚠ 某服务启动异常(下方逐项诊断)"
sleep 6
S1=$(systemctl is-active vncbrowser); S2=$(systemctl is-active novnc-web)
echo "  vncbrowser: $S1 / novnc-web: $S2"
ss -tln | grep -q ":5901 " && echo "  5901(Xvnc·仅本机) ✓" || echo "  ⛔ 5901 未起,查: journalctl -u vncbrowser -n 20"
ss -tln | grep -q ":6080 " && echo "  6080(noVNC·仅本机) ✓" || echo "  ⛔ 6080 未起,查: journalctl -u novnc-web -n 20"
sleep 3; CH=$(pgrep -u "$VUSER" -f "^/usr/bin/google-chrome" | wc -l)
[ "$CH" -gt 0 ] 2>/dev/null && echo "  Chrome 已拉起(主进程$CH) ✓" || echo "  (Chrome 若装了稍后自启,xstartup 内 4 秒延迟; 主进程 cmd=/usr/bin/google-chrome)"
echo ""
echo "═══════════════ 安装完成 ═══════════════"
echo "  入口: https://$DOMAIN/novnc/vnc.html?path=novnc/websockify&autoconnect=true"
echo "        (⚠ 必须带 ?path=novnc/websockify — 子路径坑,noVNC 默认连根路径会报无法连接)"
echo "  第一道门: basic auth ← $AUTH_FILE"
echo "  第二道门: VNC 密码 = $VP  (记好,只显示这一次)"
echo "  纪律: RDP 里别再开 Chrome — 同一 profile 双开=锁冲突"
echo "════════════════════════════════════════"
