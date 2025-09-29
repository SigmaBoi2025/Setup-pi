#!/usr/bin/env bash
set -euo pipefail

### ====== CONFIG ======
USERNAME="pi-it"
PASSWORD="Sigma@2024"
GIT_NAME="SigmaBoi2025"
GIT_EMAIL="sigma.tang3"
REPO_URL="https://github.com/SigmaBoi2025/IotBox.git"
PROJECT_BASE="/home/${USERNAME}/Project"
PROJECT_DIR="${PROJECT_BASE}/IotBox"
NODE_VERSION="18.20.8"
NVM_DIR="/home/${USERNAME}/.nvm"
NODE_BIN="${NVM_DIR}/versions/node/v${NODE_VERSION}/bin"
SERVICE1="iot-box.service"
SERVICE2="auto-browser-on-start.service"
### =====================

echo "==> Kiểm tra quyền root..."
if [[ "${EUID}" -ne 0 ]]; then
  echo "Vui lòng chạy: sudo bash $0"
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "==> Cập nhật hệ thống & cài gói cần thiết..."
apt-get update -y
DEBIAN_FRONTEND=noninteractive apt-get upgrade -y
apt-get install -y git curl ca-certificates build-essential \
  lightdm chromium-browser || true

echo "==> Tạo user ${USERNAME} (nếu chưa có) và cấp quyền sudo..."
if id -u "${USERNAME}" >/dev/null 2>&1; then
  echo "User ${USERNAME} đã tồn tại. Đặt lại mật khẩu."
else
  adduser --disabled-password --gecos "" "${USERNAME}"
fi
echo "${USERNAME}:${PASSWORD}" | chpasswd
usermod -aG sudo "${USERNAME}"

echo "==> Bật auto-login LightDM cho user ${USERNAME}..."
mkdir -p /etc/lightdm/lightdm.conf.d
cat >/etc/lightdm/lightdm.conf.d/50-autologin.conf <<EOF
[Seat:*]
autologin-user=${USERNAME}
EOF

echo "==> Cài nvm + Node ${NODE_VERSION} cho user ${USERNAME}..."
# Cài nvm cho user (nếu chưa)
sudo -u "${USERNAME}" bash -lc 'command -v nvm >/dev/null 2>&1 || \
  (curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.7/install.sh | bash)'

# Cài Node và đặt default
sudo -u "${USERNAME}" bash -lc "
  export NVM_DIR='${NVM_DIR}';
  [ -s \"\$NVM_DIR/nvm.sh\" ] && . \"\$NVM_DIR/nvm.sh\";
  nvm install ${NODE_VERSION};
  nvm alias default ${NODE_VERSION};
  node -v; npm -v
"

echo "==> Cấu hình Git (global) cho user ${USERNAME}..."
sudo -u "${USERNAME}" git config --global user.name "${GIT_NAME}"
sudo -u "${USERNAME}" git config --global user.email "${GIT_EMAIL}"

echo "==> Tạo thư mục project & clone repository..."
install -d -o "${USERNAME}" -g "${USERNAME}" "${PROJECT_BASE}"
sudo -u "${USERNAME}" bash -lc "
  cd '${PROJECT_BASE}';
  if [ -d '${PROJECT_DIR}' ]; then
    echo 'Repo đã tồn tại, bỏ qua bước clone.';
  else
    git clone '${REPO_URL}';
  fi
"

echo "==> Cài dependency Node (npm install)..."
sudo -u "${USERNAME}" bash -lc "
  export PATH='${NODE_BIN}':\$PATH;
  cd '${PROJECT_DIR}';
  if command -v npm >/dev/null 2>&1; then
    (npm ci || npm install);
  else
    '${NODE_BIN}/npm' ci || '${NODE_BIN}/npm' install
  fi
"

echo "==> Copy 2 file service vào /etc/systemd/system ..."
for svc in "${SERVICE1}" "${SERVICE2}"; do
  if [[ -f "${SCRIPT_DIR}/${svc}" ]]; then
    cp -f "${SCRIPT_DIR}/${svc}" /etc/systemd/system/
  else
    echo "CẢNH BÁO: Không tìm thấy ${svc} trong ${SCRIPT_DIR}. Bỏ qua."
  fi
done

# Các hàm nhỏ để tiêm/sửa cấu hình trong service
ensure_line_under_section() {
  local file="$1" section="$2" keyline="$3"
  # Nếu đã có dòng keyline thì thôi; nếu chưa, chèn ngay sau [section]
  grep -qE "^[[:space:]]*${keyline//\//\\/}[[:space:]]*$" "$file" 2>/dev/null && return 0
  awk -v sec="$section" -v line="$keyline" '
    BEGIN{ins=0}
    /^\[.*\]$/{
      if (tolower($0)=="[" tolower(sec) "]") {print; getlinebuf=""; ins=1; next}
      if (ins==1) {print line; ins=0}
    }
    {print}
    END{if (ins==1) print line}
  ' "$file" > "${file}.tmp" && mv "${file}.tmp" "$file"
}

replace_or_add_kv() {
  local file="$1" section="$2" key="$3" value="$4"
  # Thay dòng key=... trong [section], nếu không có thì chèn
  awk -v sec="$section" -v key="$key" -v val="$value" '
    BEGIN{insec=0; done=0}
    /^\[.*\]$/{
      if (insec==1 && done==0){print key"="val; done=1}
      insec=(tolower($0)=="[" tolower(sec) "]")
      print; next
    }
    {
      if (insec==1 && $0 ~ "^[[:space:]]*"key"=" ){
        print key"="val; done=1; next
      }
      print
    }
    END{
      if (done==0 && insec==1){print key"="val}
    }
  ' "$file" > "${file}.tmp" && mv "${file}.tmp" "$file"
}

safe_sed_regex_replace() {
  local file="$1" pattern="$2" repl="$3"
  # Thay thế nếu tìm thấy pattern
  if grep -Eq "${pattern}" "$file"; then
    sed -E -i "s|${pattern}|${repl}|g" "$file"
  fi
}

echo "==> Chuẩn hoá iot-box.service (user, Node path, WantedBy)..."
IOT_SVC="/etc/systemd/system/${SERVICE1}"
if [[ -f "${IOT_SVC}" ]]; then
  replace_or_add_kv "${IOT_SVC}" "Service" "User" "${USERNAME}"
  # Sửa đường dẫn node/npm về v18.20.8
  safe_sed_regex_replace "${IOT_SVC}" "/home/[^/]+/.nvm/versions/node/v[0-9.]+/bin/node" "${NODE_BIN}/node"
  safe_sed_regex_replace "${IOT_SVC}" "/home/[^/]+/.nvm/versions/node/v[0-9.]+/bin/npm"  "${NODE_BIN}/npm"
  # Đảm bảo PATH có Node 18
  ensure_line_under_section "${IOT_SVC}" "Service" "Environment=PATH=${NODE_BIN}:/usr/bin:/bin"
  # Đảm bảo target
  replace_or_add_kv "${IOT_SVC}" "Install" "WantedBy" "multi-user.target"
else
  echo "CẢNH BÁO: Không tìm thấy ${IOT_SVC} — bỏ qua chuẩn hoá."
fi

echo "==> Chuẩn hoá auto-browser-on-start.service (user, DISPLAY/XAUTH, thứ tự)..."
BROWSER_SVC="/etc/systemd/system/${SERVICE2}"
if [[ -f "${BROWSER_SVC}" ]]; then
  replace_or_add_kv "${BROWSER_SVC}" "Service" "User" "${USERNAME}"
  ensure_line_under_section "${BROWSER_SVC}" "Service" "Environment=DISPLAY=:0"
  ensure_line_under_section "${BROWSER_SVC}" "Service" "Environment=XAUTHORITY=/home/${USERNAME}/.Xauthority"
  # Đảm bảo chạy sau GUI & iot-box
  ensure_line_under_section "${BROWSER_SVC}" "Unit" "After=graphical.target iot-box.service"
  ensure_line_under_section "${BROWSER_SVC}" "Unit" "Requires=graphical.target iot-box.service"
  replace_or_add_kv "${BROWSER_SVC}" "Install" "WantedBy" "graphical.target"
else
  echo "CẢNH BÁO: Không tìm thấy ${BROWSER_SVC} — bỏ qua chuẩn hoá."
fi

echo "==> Reload systemd & enable services..."
systemctl daemon-reload
systemctl enable "${SERVICE1}" || true
systemctl enable "${SERVICE2}" || true

echo "==> Start thử services lần đầu..."
systemctl restart "${SERVICE1}" || true
sleep 2
systemctl restart "${SERVICE2}" || true

echo "==> Kiểm tra nhanh trạng thái:"
systemctl --no-pager --lines=5 status "${SERVICE1}" || true
systemctl --no-pager --lines=5 status "${SERVICE2}" || true

echo "==> Hoàn tất. Bạn nên reboot để kiểm tra auto-login + auto start:"
echo "sudo reboot"
