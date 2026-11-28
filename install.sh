#!/usr/bin/env bash
set -euo pipefail

RELEASES="https://github.com/fiqulone/fiqul-os-releases"
UPDATE_PUBKEY="4CEuJ3vMGek4l7wPEa644sCveEvdsERzBkG3EXZcaik="
INSTALL_DIR="/opt/panelhome"
DATA_DIR="/var/lib/panelhome"
ENV_FILE="$INSTALL_DIR/panelhome.env"

info() { printf '%s\n' "$*"; }
die() { printf 'Gagal: %s\n' "$*" >&2; exit 1; }
rand() { tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$1"; }

TTY=""
if ( : > /dev/tty ) 2>/dev/null; then TTY="/dev/tty"; fi

ask() {
  local var="$1" prompt="$2" def="${3:-}" val=""
  if [ -n "${!var:-}" ]; then return 0; fi
  if [ -n "$TTY" ]; then
    printf '%s' "$prompt" > "$TTY"
    IFS= read -r val < "$TTY" || val=""
  fi
  printf -v "$var" '%s' "${val:-$def}"
}

ask_secret() {
  local var="$1" prompt="$2" val=""
  if [ -n "${!var:-}" ]; then return 0; fi
  if [ -n "$TTY" ]; then
    printf '%s' "$prompt" > "$TTY"
    IFS= read -rs val < "$TTY" || val=""
    printf '\n' > "$TTY"
  fi
  printf -v "$var" '%s' "$val"
}

[ "$(id -u)" = "0" ] || die "jalankan sebagai root: sudo bash install.sh"
command -v systemctl >/dev/null 2>&1 || die "systemd tidak ditemukan; installer ini untuk Debian/Ubuntu dengan systemd"
[ -r /etc/os-release ] || die "/etc/os-release tidak ditemukan"
. /etc/os-release
case "${ID:-}" in
  debian|ubuntu) ;;
  *) die "distro ${ID:-tidak dikenal} belum didukung; installer ini untuk Debian/Ubuntu" ;;
esac

case "$(uname -m)" in
  x86_64|amd64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *) die "arsitektur $(uname -m) belum didukung (tersedia: amd64, arm64)" ;;
esac
info "PanelHome (FIQUL OS) — pemasangan di ${PRETTY_NAME:-$ID}, arsitektur $ARCH"

INSTALL_USER="${INSTALL_USER:-}"
INSTALL_PASSWORD="${INSTALL_PASSWORD:-}"
INSTALL_DOMAIN="${INSTALL_DOMAIN:-}"
INSTALL_MODE="${INSTALL_MODE:-}"
ask INSTALL_USER "Username admin panel [admin]: " "admin"
ask_secret INSTALL_PASSWORD "Password admin panel (kosongkan untuk dibuatkan acak): "
if [ -z "$INSTALL_PASSWORD" ]; then
  INSTALL_PASSWORD="$(rand 16)"
  PASSWORD_BARU=1
else
  PASSWORD_BARU=0
fi
ask INSTALL_DOMAIN "Domain untuk panel (contoh panel.contoh.com, kosongkan bila belum ada): " ""
if [ -z "$INSTALL_MODE" ]; then
  if [ -n "$INSTALL_DOMAIN" ]; then
    info "Cara panel diakses dari internet:"
    info "  1) Cloudflare Tunnel (otomatis: tunnel + DNS + gerbang email Access)"
    info "  2) nginx + SSL Let's Encrypt (domain harus sudah mengarah ke IP server ini)"
    info "  3) Lewati dulu (panel hanya di jaringan lokal / atur sendiri nanti)"
    PILIH=""
    ask PILIH "Pilih [1]: " "1"
    case "$PILIH" in
      2) INSTALL_MODE="nginx" ;;
      3) INSTALL_MODE="none" ;;
      *) INSTALL_MODE="cloudflare" ;;
    esac
  else
    INSTALL_MODE="none"
  fi
fi
case "$INSTALL_MODE" in
  cloudflare|nginx|none) ;;
  *) die "INSTALL_MODE tidak dikenal: $INSTALL_MODE (cloudflare|nginx|none)" ;;
esac
if [ "$INSTALL_MODE" != "none" ] && [ -z "$INSTALL_DOMAIN" ]; then
  die "mode $INSTALL_MODE membutuhkan domain; isi INSTALL_DOMAIN atau pilih mode none"
fi

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  info "Memasang Docker dari script resmi get.docker.com..."
  curl -fsSL https://get.docker.com | sh
fi
systemctl enable --now docker >/dev/null 2>&1 || true
docker compose version >/dev/null 2>&1 || die "Docker Compose plugin tidak tersedia sesudah pemasangan Docker"

MANIFEST_URL="$RELEASES/releases/latest/download/manifest-linux-$ARCH.json"
info "Mengambil manifest rilis terbaru..."
MANIFEST="$(curl -fsSL "$MANIFEST_URL")" || die "tidak bisa mengambil $MANIFEST_URL"
BIN_URL="$(printf '%s' "$MANIFEST" | grep -o '"url":"[^"]*"' | head -1 | cut -d'"' -f4)"
BIN_SHA="$(printf '%s' "$MANIFEST" | grep -o '"sha256":"[^"]*"' | head -1 | cut -d'"' -f4)"
VERSION="$(printf '%s' "$MANIFEST" | grep -o '"version":"[^"]*"' | head -1 | cut -d'"' -f4)"
[ -n "$BIN_URL" ] && [ -n "$BIN_SHA" ] || die "manifest rilis tidak lengkap"
TMP_BIN="$(mktemp)"
trap 'rm -f "$TMP_BIN"' EXIT
info "Mengunduh PanelHome v$VERSION ($ARCH)..."
curl -fsSL -o "$TMP_BIN" "$BIN_URL" || die "unduh binary gagal"
printf '%s  %s\n' "$BIN_SHA" "$TMP_BIN" | sha256sum -c - >/dev/null || die "sha256 binary tidak cocok; unduhan dibatalkan"

mkdir -p "$INSTALL_DIR/adminer" "$DATA_DIR"
if [ -f "$INSTALL_DIR/panelhome" ]; then
  cp "$INSTALL_DIR/panelhome" "$INSTALL_DIR/panelhome.bak"
fi
install -m 755 "$TMP_BIN" "$INSTALL_DIR/panelhome"

case "$INSTALL_MODE" in
  none) ADDR="0.0.0.0:8091" ;;
  *) ADDR="127.0.0.1:8091" ;;
esac

ENV_BARU=0
if [ ! -f "$ENV_FILE" ]; then
  ENV_BARU=1
  cat > "$ENV_FILE" <<EOF
PANELHOME_ADDR=$ADDR
PANELHOME_DATA_DIR=$DATA_DIR
PANELHOME_SECRET_KEY=$(rand 48)
PANELHOME_ADMIN_USERNAME=$INSTALL_USER
PANELHOME_ADMIN_PASSWORD=$INSTALL_PASSWORD
PANELHOME_COOKIE_SECURE=auto
PANELHOME_ADMINER_PORT=8082
PANELHOME_DBGATE_PORT=3001
PANELHOME_SITES_DIR=/var/lib
PANELHOME_DOMAIN=$INSTALL_DOMAIN
PANELHOME_UPDATE_MANIFEST=$MANIFEST_URL
PANELHOME_UPDATE_PUBLIC_KEY=$UPDATE_PUBKEY
EOF
  chmod 600 "$ENV_FILE"
else
  info "Konfigurasi lama dipertahankan ($ENV_FILE)."
  for KEYVAL in "PANELHOME_UPDATE_MANIFEST=$MANIFEST_URL" "PANELHOME_UPDATE_PUBLIC_KEY=$UPDATE_PUBKEY" "PANELHOME_DBGATE_PORT=3001" "PANELHOME_ADMINER_PORT=8082"; do
    KEY="${KEYVAL%%=*}"
    grep -q "^$KEY=" "$ENV_FILE" || echo "$KEYVAL" >> "$ENV_FILE"
  done
  if [ -n "$INSTALL_DOMAIN" ] && ! grep -q '^PANELHOME_DOMAIN=.' "$ENV_FILE"; then
    if grep -q '^PANELHOME_DOMAIN=' "$ENV_FILE"; then
      sed -i "s|^PANELHOME_DOMAIN=.*|PANELHOME_DOMAIN=$INSTALL_DOMAIN|" "$ENV_FILE"
    else
      echo "PANELHOME_DOMAIN=$INSTALL_DOMAIN" >> "$ENV_FILE"
    fi
  fi
  chmod 600 "$ENV_FILE"
fi

cat > "$INSTALL_DIR/adminer/Dockerfile" <<'EOF'
FROM adminer:6.3.1
USER root
RUN apk add --no-cache libpq && apk add --no-cache --virtual .build-deps $PHPIZE_DEPS postgresql-dev && docker-php-ext-install pgsql && apk del .build-deps
USER adminer
EOF

cat > /usr/local/bin/panelhome-adminer-net.sh <<'EOF'
#!/bin/bash
TOOLS="panelhome-adminer panelhome-dbgate"
for net in $(docker network ls --format '{{.Name}}' | grep -E '^(panelhome|site)-.*_default$'); do
  [ "$net" = "panelhome-dbgate_default" ] && continue
  members=$(docker network inspect "$net" -f '{{range .Containers}}{{.Name}} {{end}}')
  others=0
  for m in $members; do
    case " $TOOLS " in
      *" $m "*) ;;
      *) others=$((others+1));;
    esac
  done
  if [ "$others" -gt 0 ]; then
    for t in $TOOLS; do
      docker container inspect "$t" >/dev/null 2>&1 || continue
      echo "$members" | grep -qw "$t" || docker network connect "$net" "$t" 2>/dev/null
    done
  else
    attached=0
    for t in $TOOLS; do
      if echo "$members" | grep -qw "$t"; then
        docker network disconnect "$net" "$t" 2>/dev/null
        attached=1
      fi
    done
    [ "$attached" = 1 ] && docker network rm "$net" 2>/dev/null
  fi
done
EOF
chmod 755 /usr/local/bin/panelhome-adminer-net.sh

cat > /etc/systemd/system/panelhome.service <<'EOF'
[Unit]
Description=PanelHome (FIQUL OS)
After=network.target docker.service
Wants=docker.service

[Service]
Type=simple
User=root
WorkingDirectory=/opt/panelhome
EnvironmentFile=/opt/panelhome/panelhome.env
ExecStart=/opt/panelhome/panelhome
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/panelhome-adminer-net.service <<'EOF'
[Unit]
Description=Sambungkan Adminer ke jaringan database PanelHome
After=docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/panelhome-adminer-net.sh
EOF

cat > /etc/systemd/system/panelhome-adminer-net.timer <<'EOF'
[Unit]
Description=Cek jaringan Adminer PanelHome tiap menit

[Timer]
OnBootSec=1min
OnUnitActiveSec=1min

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable panelhome panelhome-adminer-net.timer >/dev/null 2>&1 || true
systemctl restart panelhome
systemctl start panelhome-adminer-net.timer >/dev/null 2>&1 || true

info "Menyiapkan Adminer (tombol Kelola database)..."
if docker build -t panelhome-adminer:6.3.1-pgsql "$INSTALL_DIR/adminer" >/dev/null 2>&1; then
  if [ "$(docker inspect -f '{{.Config.Image}}' panelhome-adminer 2>/dev/null)" != "panelhome-adminer:6.3.1-pgsql" ]; then
    docker rm -f panelhome-adminer >/dev/null 2>&1 || true
    docker run -d --name panelhome-adminer --restart unless-stopped -p 127.0.0.1:8082:8080 panelhome-adminer:6.3.1-pgsql >/dev/null
  fi
  /usr/local/bin/panelhome-adminer-net.sh || true
  info "Adminer siap."
else
  info "Adminer belum terbangun (butuh internet untuk image dasar). Panel tetap jalan; ulangi nanti: docker build -t panelhome-adminer:6.3.1-pgsql $INSTALL_DIR/adminer"
fi

SEHAT=0
for _ in $(seq 1 30); do
  if curl -s -o /dev/null http://127.0.0.1:8091/api/v1/health; then SEHAT=1; break; fi
  sleep 1
done
[ "$SEHAT" = "1" ] || die "panel tidak menjawab di 127.0.0.1:8091; cek: journalctl -u panelhome -n 50"
systemctl is-active panelhome >/dev/null || die "service panelhome tidak aktif"

nginx_setup() {
  local domain="$1"
  INSTALL_EMAIL="${INSTALL_EMAIL:-}"
  ask INSTALL_EMAIL "Email untuk pemberitahuan sertifikat Let's Encrypt (boleh kosong): " ""
  for PORT in 80 443; do
    if ss -ltn "sport = :$PORT" 2>/dev/null | grep -q LISTEN; then
      if ! ss -ltnp "sport = :$PORT" 2>/dev/null | grep -q nginx; then
        die "port $PORT sudah dipakai proses lain (bukan nginx); bebaskan dulu atau pilih mode cloudflare"
      fi
    fi
  done
  local resolved public
  resolved="$(getent hosts "$domain" | awk '{print $1}' | head -1)"
  public="$(curl -fsS --max-time 10 https://api.ipify.org 2>/dev/null || true)"
  if [ -n "$resolved" ] && [ -n "$public" ] && [ "$resolved" != "$public" ]; then
    info "Peringatan: DNS $domain mengarah ke $resolved, sedangkan IP publik server ini $public."
    info "Sertifikat Let's Encrypt kemungkinan gagal sampai DNS diperbaiki."
    if [ "${INSTALL_YES:-}" != "1" ]; then
      LANJUT=""
      ask LANJUT "Tetap lanjutkan? [y/N]: " "N"
      case "$LANJUT" in y|Y) ;; *) die "dibatalkan; perbaiki DNS $domain ke $public lalu jalankan ulang installer" ;; esac
    fi
  fi
  info "Memasang nginx + certbot..."
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq || die "apt-get update gagal; periksa repository paket server ini"
  apt-get install -y -qq nginx certbot python3-certbot-nginx >/dev/null || die "pemasangan nginx/certbot gagal"
  cat > /etc/nginx/sites-available/panelhome.conf <<EOF
server {
    listen 80;
    server_name $domain;
    client_max_body_size 200m;
    location / {
        proxy_pass http://127.0.0.1:8091;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }
}
EOF
  ln -sf /etc/nginx/sites-available/panelhome.conf /etc/nginx/sites-enabled/panelhome.conf
  nginx -t >/dev/null 2>&1 || die "konfigurasi nginx tidak valid; periksa /etc/nginx/sites-available/panelhome.conf"
  systemctl enable --now nginx >/dev/null 2>&1 || true
  systemctl reload nginx || systemctl restart nginx
  info "Meminta sertifikat SSL untuk $domain..."
  local certargs=(--nginx -d "$domain" --non-interactive --agree-tos --redirect)
  if [ -n "$INSTALL_EMAIL" ]; then
    certargs+=(-m "$INSTALL_EMAIL")
  else
    certargs+=(--register-unsafely-without-email)
  fi
  if certbot "${certargs[@]}" >/dev/null 2>&1; then
    systemctl reload nginx || true
    NGINX_SSL=1
    info "SSL aktif untuk $domain."
  else
    NGINX_SSL=0
    info "Sertifikat belum terbit (biasanya DNS belum mengarah ke server ini atau port 80 tertutup)."
    info "Panel tetap bisa dibuka lewat http://$domain; ulangi nanti: certbot --nginx -d $domain"
  fi
}

json_body() {
  python3 -c 'import json,sys; print(json.dumps(dict(p.split("=",1) for p in sys.argv[1:])))' "$@"
}

cf_setup() {
  local domain="$1"
  INSTALL_CF_TOKEN="${INSTALL_CF_TOKEN:-}"
  ask_secret INSTALL_CF_TOKEN "API token Cloudflare (izin: Tunnel Edit, Zone Read + DNS Edit, Access Apps and Policies Edit): "
  [ -n "$INSTALL_CF_TOKEN" ] || die "mode cloudflare membutuhkan API token Cloudflare"
  INSTALL_CF_EMAIL="${INSTALL_CF_EMAIL:-${INSTALL_EMAIL:-}}"
  ask INSTALL_CF_EMAIL "Email admin untuk gerbang Cloudflare Access: " ""
  [ -n "$INSTALL_CF_EMAIL" ] || die "mode cloudflare membutuhkan email admin untuk Access"
  if ! command -v python3 >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq && apt-get install -y -qq python3 >/dev/null || die "python3 dibutuhkan untuk membaca jawaban API Cloudflare"
  fi
  local zones zone_id account_id
  zones="$(curl -fsSL -H "Authorization: Bearer $INSTALL_CF_TOKEN" "https://api.cloudflare.com/client/v4/zones?per_page=50")" || die "token Cloudflare ditolak atau API Cloudflare tidak terjangkau"
  read -r zone_id account_id <<< "$(printf '%s' "$zones" | DOM="$domain" python3 -c '
import json,os,sys
d=json.load(sys.stdin)
dom=os.environ["DOM"]
best=None
for z in d.get("result",[]):
    n=z.get("name","")
    if dom==n or dom.endswith("."+n):
        if best is None or len(n)>len(best[0]): best=(n,z.get("id",""),z.get("account",{}).get("id",""))
print((best[1]+" "+best[2]) if best else "")')"
  [ -n "$zone_id" ] || die "domain $domain tidak ditemukan di akun Cloudflare pemilik token ini"
  info "Zona Cloudflare untuk $domain terdeteksi; menyimpan pengaturan ke panel..."
  local puser ppass jar api origin
  puser="$(grep '^PANELHOME_ADMIN_USERNAME=' "$ENV_FILE" | cut -d= -f2-)"
  ppass="$(grep '^PANELHOME_ADMIN_PASSWORD=' "$ENV_FILE" | cut -d= -f2-)"
  api="http://127.0.0.1:8091/api/v1"
  origin="http://127.0.0.1:8091"
  jar="$(mktemp)"
  curl -fsS -c "$jar" -H 'Content-Type: application/json' -d "$(json_body username="$puser" password="$ppass")" "$api/auth/login" >/dev/null || die "tidak bisa masuk ke API panel lokal"
  curl -fsS -b "$jar" -H 'Content-Type: application/json' -H "Origin: $origin" -X PUT -d "$(json_body value="$INSTALL_CF_TOKEN")" "$api/settings/cf_api_token" >/dev/null || die "gagal menyimpan token Cloudflare di panel"
  curl -fsS -b "$jar" -H 'Content-Type: application/json' -H "Origin: $origin" -X PUT -d "$(json_body value="$zone_id")" "$api/settings/cf_zone_id" >/dev/null || die "gagal menyimpan zone id di panel"
  curl -fsS -b "$jar" -H 'Content-Type: application/json' -H "Origin: $origin" -X PUT -d "$(json_body value="$account_id")" "$api/settings/cf_account_id" >/dev/null || die "gagal menyimpan account id di panel"
  local tunnels token=""
  tunnels="$(curl -fsS -b "$jar" "$api/tunnel")" || die "gagal membaca daftar tunnel panel"
  if printf '%s' "$tunnels" | grep -q '"cfTunnelId"'; then
    info "Tunnel Cloudflare sudah terdaftar di panel; token connector hanya tampil sekali saat pembuatan."
    token="${INSTALL_CF_TUNNEL_TOKEN:-}"
    [ -n "$token" ] || die "isi INSTALL_CF_TUNNEL_TOKEN dengan token connector yang ada, atau hapus tunnel lewat panel lalu jalankan ulang installer"
  else
    token="$(curl -fsS -b "$jar" -H 'Content-Type: application/json' -H "Origin: $origin" -X POST -d '{"name":"panelhome"}' "$api/tunnel" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("token",""))')" || die "pembuatan tunnel gagal"
    [ -n "$token" ] || die "pembuatan tunnel tidak mengembalikan token connector"
  fi
  if ! curl -fsS -b "$jar" -H 'Content-Type: application/json' -H "Origin: $origin" -X POST -d "$(json_body hostname="$domain" target="http://localhost:8091")" "$api/tunnel/routes" >/dev/null 2>&1; then
    curl -fsS -b "$jar" "$api/tunnel/routes" | grep -q "\"$domain\"" || die "gagal membuat route hostname $domain"
    info "Route $domain sudah ada; dilanjutkan."
  fi
  local access_body
  access_body="$(CFE="$INSTALL_CF_EMAIL" python3 -c 'import json,os; print(json.dumps({"enabled":True,"emails":[os.environ["CFE"]]}))')"
  curl -fsS -b "$jar" -H 'Content-Type: application/json' -H "Origin: $origin" -X PUT -d "$access_body" "$api/security/access" >/dev/null || die "gagal mengaktifkan Cloudflare Access (cek izin token: Access Apps and Policies Edit)"
  rm -f "$jar"
  info "Mengunduh cloudflared..."
  curl -fsSL -o /usr/local/bin/cloudflared "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$ARCH" || die "unduh cloudflared gagal"
  chmod 755 /usr/local/bin/cloudflared
  printf 'TUNNEL_TOKEN=%s\n' "$token" > "$INSTALL_DIR/connector.env"
  chmod 600 "$INSTALL_DIR/connector.env"
  cat > /etc/systemd/system/panelhome-connector.service <<'EOF'
[Unit]
Description=Cloudflare Tunnel connector untuk PanelHome
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
EnvironmentFile=/opt/panelhome/connector.env
ExecStart=/usr/local/bin/cloudflared tunnel --no-autoupdate run
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now panelhome-connector >/dev/null 2>&1 || true
  systemctl restart panelhome-connector
  info "Menunggu $domain menjawab lewat tunnel..."
  local code="000"
  for _ in $(seq 1 18); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "https://$domain" || echo 000)"
    [ "$code" = "302" ] || [ "$code" = "200" ] && break
    sleep 5
  done
  case "$code" in
    302) CF_SELESAI=1; info "$domain aktif dan terlindungi gerbang email Cloudflare Access." ;;
    200) CF_SELESAI=1; info "$domain aktif lewat tunnel (gerbang Access mungkin masih menyebar; coba buka dari tab samaran)." ;;
    *) info "Peringatan: $domain belum menjawab (kode $code). Cek: systemctl status panelhome-connector, dan DNS di Cloudflare." ;;
  esac
}

case "$INSTALL_MODE" in
  cloudflare)
    cf_setup "$INSTALL_DOMAIN"
    ;;
  nginx)
    nginx_setup "$INSTALL_DOMAIN"
    ;;
esac

IPLAN="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')"
[ -n "$IPLAN" ] || IPLan="$(hostname -I 2>/dev/null | awk '{print $1}')"
info ""
info "=== PanelHome v$VERSION terpasang ==="
if [ "$INSTALL_MODE" = "none" ]; then
  info "Alamat panel (jaringan lokal): http://$IPLAN:8091"
elif [ "$INSTALL_MODE" = "nginx" ] && [ "${NGINX_SSL:-0}" = "1" ]; then
  info "Alamat panel: https://$INSTALL_DOMAIN"
elif [ "$INSTALL_MODE" = "nginx" ]; then
  info "Alamat panel: http://$INSTALL_DOMAIN (SSL belum aktif, lihat catatan di atas)"
elif [ "$INSTALL_MODE" = "cloudflare" ] && [ "${CF_SELESAI:-0}" = "1" ]; then
  info "Alamat panel: https://$INSTALL_DOMAIN"
  info "Gerbang email Access aktif untuk: ${INSTALL_CF_EMAIL:-email admin yang diisi}"
else
  info "Domain panel: https://$INSTALL_DOMAIN (sesudah langkah $INSTALL_MODE di atas selesai)"
  info "Selama belum selesai, panel bisa dibuka lokal di server: http://127.0.0.1:8091"
fi
if [ "$ENV_BARU" = "1" ]; then
  info "Username: $INSTALL_USER"
  info "Password: $INSTALL_PASSWORD"
  info "(kredensial juga tersimpan di $ENV_FILE — simpan baik-baik)"
else
  info "Kredensial mengikuti konfigurasi lama (tidak berubah)."
fi
