#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# IDAWS — otonomi yiginini baslat (systemd ve `idaws start` bunu cagirir)
#
# Ortamdan okunanlar:
#   IDAWS_WS        workspace kok dizini      (varsayilan ~/idaws_ws)
#   IDAWS_LOG_DIR   kayit dizini              (varsayilan $IDAWS_WS/recordings)
#   IDAWS_LIDAR     Slamtec modeli            (varsayilan a1)
#   IDAWS_USE_YOLO  true/false                (varsayilan false)
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

IDAWS_WS="${IDAWS_WS:-$HOME/idaws_ws}"
IDAWS_LOG_DIR="${IDAWS_LOG_DIR:-$IDAWS_WS/recordings}"
IDAWS_LIDAR="${IDAWS_LIDAR:-a1}"
IDAWS_USE_YOLO="${IDAWS_USE_YOLO:-false}"

export IDAWS_WS IDAWS_LOG_DIR
mkdir -p "$IDAWS_LOG_DIR"

# ROS setup betikleri tanimsiz degiskene dokunuyor; `set -u` acikken burada
# olurduk. Sadece sourcing suresince kapatiyoruz.
set +u
# shellcheck disable=SC1091
source /opt/ros/humble/setup.bash

if [ ! -f "$IDAWS_WS/install/setup.bash" ]; then
    echo "[idaws] HATA: $IDAWS_WS/install/setup.bash yok — once ./install.sh calistir." >&2
    exit 1
fi
# shellcheck disable=SC1091
source "$IDAWS_WS/install/setup.bash"
set -u

# Seri portlar hazir mi? udev sembolik adlari USB yeniden numaralandirmasina
# karsi koruma sagliyor ama cihazin FIZIKSEL olarak takili olmasi gerekiyor.
for dev in /dev/idaws_lidar /dev/idaws_pixhawk; do
    if [ ! -e "$dev" ]; then
        echo "[idaws] UYARI: $dev yok — ilgili donanim takili degil veya udev kurali uymuyor."
        echo "[idaws]         Teshis: $(dirname "$0")/detect-serial.sh"
    fi
done

echo "[idaws] baslatiliyor — LiDAR=$IDAWS_LIDAR  yolo=$IDAWS_USE_YOLO  kayit=$IDAWS_LOG_DIR"

# exec: launch surecinin PID'i bu betigin PID'i olur, boylece systemd'nin
# gonderdigi SIGINT dogrudan launch'a ulasir ve node'lar kayitlarini kapatir.
exec ros2 launch idaws_jetson jetson_launch.py \
    lidar_model:="$IDAWS_LIDAR" \
    use_yolo:="$IDAWS_USE_YOLO"
