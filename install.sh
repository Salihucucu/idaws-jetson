#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# IDAWS — Jetson kurulumu (tak calistir)
#
#   ./install.sh              hepsini kur
#   ./install.sh udev         sadece seri port kurallarini kur
#   ./install.sh service      sadece systemd birimlerini kur
#   ./install.sh build        sadece workspace'i yeniden derle
#
# Yaptiklari:
#   1. ROS 2 Humble ve sistem bagimliliklarini dogrular/kurar
#   2. ~/idaws_ws olusturur; idaws deposunu klonlar (sllidar_ros2 ELLE eklenir)
#   3. Bu depodaki idaws_jetson paketini workspace'e baglar
#   4. colcon ile derler
#   5. udev kurallarini kurar (/dev/idaws_lidar, /dev/idaws_pixhawk)
#   6. hotspot + otonomi systemd birimlerini kurar
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDAWS_WS="${IDAWS_WS:-$HOME/idaws_ws}"
LOG_DIR="${IDAWS_LOG_DIR:-$IDAWS_WS/recordings}"
RUN_USER="${SUDO_USER:-$USER}"

IDAWS_REPO="${IDAWS_REPO:-https://github.com/Salihucucu/idaws.git}"

# sllidar_ros2 BU BETIK TARAFINDAN KLONLANMAZ. Jetson'da zaten kurulu ve elle
# yonetiliyor; ustune yazmak yerel degisiklikleri silebilirdi. Yalnizca
# workspace'de olup olmadigi denetlenir.

red() { printf '\033[31m%s\033[0m\n' "$*"; }
grn() { printf '\033[32m%s\033[0m\n' "$*"; }
ylw() { printf '\033[33m%s\033[0m\n' "$*"; }
hdr() { echo; printf '\033[1m── %s ──\033[0m\n' "$*"; }

# ═══════════════════════════ 1. Bagimliliklar ═══════════════════════════
step_deps() {
    hdr "Bagimliliklar"

    if [ ! -f /opt/ros/humble/setup.bash ]; then
        red "ROS 2 Humble bulunamadi (/opt/ros/humble)."
        echo
        echo "Jetson'da JetPack 5.x + Ubuntu 20.04 kullaniyorsan Humble ikili"
        echo "paketi YOKTUR; ya JetPack 6 (Ubuntu 22.04) kur ya da Humble'i"
        echo "kaynaktan derle. Kurulum: https://docs.ros.org/en/humble/Installation.html"
        exit 1
    fi
    grn "ROS 2 Humble bulundu"

    local pkgs=(
        git python3-pip python3-colcon-common-extensions python3-rosdep
        python3-opencv python3-numpy python3-serial python3-flask
        ros-humble-sensor-msgs ros-humble-nav-msgs
        network-manager iw
    )
    local missing=()
    for p in "${pkgs[@]}"; do
        dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p")
    done

    if [ ${#missing[@]} -gt 0 ]; then
        grn "Eksik paketler kuruluyor: ${missing[*]}"
        sudo apt-get update
        sudo apt-get install -y --no-install-recommends "${missing[@]}"
    else
        grn "Tum apt bagimliliklari kurulu"
    fi

    # pymavlink apt'te yok; otopilot koprusu icin sart.
    python3 -c 'import pymavlink' 2>/dev/null \
        || { grn "pymavlink kuruluyor"; pip3 install --user "pymavlink>=2.4.37"; }

    # Seri portlara erisim icin kullanici dialout grubunda olmali.
    if ! id -nG "$RUN_USER" | grep -qw dialout; then
        ylw "$RUN_USER dialout grubunda degil — ekleniyor"
        sudo usermod -aG dialout "$RUN_USER"
        ylw "DIKKAT: bu degisiklik icin oturumu kapatip acman gerekiyor."
    fi
}

# ═══════════════════════════ 2. Workspace ═══════════════════════════
clone_or_update() {
    local url="$1" dest="$2" ref="${3:-}"
    if [ -d "$dest/.git" ]; then
        grn "guncelleniyor: $(basename "$dest")"
        git -C "$dest" fetch --all --quiet || ylw "  fetch basarisiz (cevrimdisi?)"
    else
        grn "klonlaniyor: $url"
        git clone --quiet "$url" "$dest"
    fi
    if [ -n "$ref" ]; then
        git -C "$dest" checkout --quiet "$ref" \
            || ylw "  $ref surumune gecilemedi, mevcut dal kullaniliyor"
    fi
}

step_workspace() {
    hdr "Workspace: $IDAWS_WS"
    mkdir -p "$IDAWS_WS/src" "$LOG_DIR"

    clone_or_update "$IDAWS_REPO" "$IDAWS_WS/src/idaws"

    # sllidar_ros2 elle ekleniyor — burada sadece var mi diye bakiyoruz.
    if [ -d "$IDAWS_WS/src/sllidar_ros2" ]; then
        grn "sllidar_ros2 bulundu (elle yonetiliyor, dokunulmadi)"
    # `ros2 pkg prefix` KULLANILMIYOR: bu noktada ROS ortami source edilmedigi
    # icin ros2 komutu PATH'te olmayabilir ve kurulu paket "yok" gorunurdu.
    elif [ -d /opt/ros/humble/share/sllidar_ros2 ] \
         || compgen -G "$IDAWS_WS/install/sllidar_ros2" >/dev/null; then
        grn "sllidar_ros2 sistemde kurulu (workspace disinda)"
    else
        ylw "sllidar_ros2 BULUNAMADI."
        ylw "LiDAR surucusu olmadan /scan bos kalir ve otonomi engel goremez."
        ylw "Kendi kopyani su dizine koy, sonra: ./install.sh build"
        ylw "  $IDAWS_WS/src/sllidar_ros2"
    fi

    # Bu depodaki ROS paketini workspace'e BAGLA (kopyalama). Boylece burada
    # yaptigin duzenleme derlemeye dogrudan yansir ve iki kopya arasinda
    # "hangisi guncel" karmasasi olmaz.
    ln -sfn "$HERE/ros2/idaws_jetson" "$IDAWS_WS/src/idaws_jetson"
    grn "idaws_jetson baglandi → $IDAWS_WS/src/idaws_jetson"

    # idaws deposunun sim tarafi Gazebo paketleri istiyor; Jetson'da bunlar
    # yok ve olmasi da gerekmiyor. rosdep'i sim bagimliliklari icin
    # zorlamiyoruz — sim testleri gelistirme makinesinde Docker ile kosuluyor.
}

# ═══════════════════════════ 3. Derleme ═══════════════════════════
step_build() {
    hdr "Derleme"
    # ROS'un setup betikleri tanimsiz degiskenlere dokunuyor (ilk sourcing'de
    # AMENT_TRACE_SETUP_FILES bos). `set -u` acikken bu, kurulumun tam burada
    # sessizce olmesi demek — o yuzden sadece sourcing suresince kapatiliyor.
    set +u
    # shellcheck disable=SC1091
    source /opt/ros/humble/setup.bash
    set -u

    # Sim paketleri (ros_gz_*) Jetson'da kurulu degil. idaws_bringup bunlari
    # yalnizca exec_depend olarak listeliyor, dolayisiyla derleme etkilenmez;
    # sadece `ros2 launch idaws_bringup sim_launch.py` calismaz — zaten
    # Jetson'da sim kosulmuyor.
    ( cd "$IDAWS_WS" && colcon build --symlink-install ) \
        || { red "Derleme basarisiz."; exit 1; }
    grn "Derleme tamam"
}

# ═══════════════════════════ 4. udev ═══════════════════════════
step_udev() {
    hdr "Seri port kurallari"
    sudo cp "$HERE/udev/99-idaws-serial.rules" /etc/udev/rules.d/
    sudo udevadm control --reload-rules
    sudo udevadm trigger --subsystem-match=tty
    grn "99-idaws-serial.rules kuruldu"

    sleep 1
    local ok=1
    for d in idaws_lidar idaws_pixhawk; do
        if [ -e "/dev/$d" ]; then
            grn "  /dev/$d → $(readlink -f "/dev/$d")"
        else
            ylw "  /dev/$d olusmadi — cihaz takili degil veya VID/PID uymuyor"
            ok=0
        fi
    done
    # `[ ... ] && echo` YAZMA: set -e altinda kosul yanlis oldugunda tum
    # `&&` listesi sifirdan farkli doner ve betik burada sessizce sonlanir —
    # her sey yolundayken kurulum yarida kalir.
    if [ "$ok" -eq 0 ]; then
        echo "     Teshis: $HERE/scripts/detect-serial.sh"
    fi
}

# ═══════════════════════════ 5. systemd ═══════════════════════════
step_service() {
    hdr "systemd birimleri"

    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN

    sed -e "s|@INSTALL_DIR@|$HERE|g" \
        "$HERE/network/idaws-hotspot.service" > "$tmp/idaws-hotspot.service"

    sed -e "s|@INSTALL_DIR@|$HERE|g" \
        -e "s|@IDAWS_WS@|$IDAWS_WS|g" \
        -e "s|@LOG_DIR@|$LOG_DIR|g" \
        -e "s|@RUN_USER@|$RUN_USER|g" \
        "$HERE/systemd/idaws.service" > "$tmp/idaws.service"

    sudo cp "$tmp/idaws-hotspot.service" "$tmp/idaws.service" /etc/systemd/system/
    sudo systemctl daemon-reload
    grn "idaws.service ve idaws-hotspot.service kuruldu"
    echo "  Acilista otomatik baslatmak icin: ./idaws enable"
}

# ═══════════════════════════ 6. PATH ═══════════════════════════
step_cli() {
    hdr "Komut satiri"
    chmod +x "$HERE/idaws" "$HERE/install.sh" \
             "$HERE/scripts/"*.sh "$HERE/network/hotspot.sh"
    sudo ln -sfn "$HERE/idaws" /usr/local/bin/idaws
    grn "'idaws' komutu her yerden calisir"
}

# ═══════════════════════════ Ana akis ═══════════════════════════
case "${1:-all}" in
    udev)    step_udev ;;
    service) step_service ;;
    build)   step_build ;;
    all)
        echo "═══════════════════════════════════════════════════════════"
        echo " IDAWS Jetson kurulumu"
        echo " workspace : $IDAWS_WS"
        echo " kayitlar  : $LOG_DIR"
        echo " kullanici : $RUN_USER"
        echo "═══════════════════════════════════════════════════════════"
        step_deps
        step_workspace
        step_build
        step_udev
        step_service
        step_cli

        cat <<EOM

═══════════════════════════════════════════════════════════
 Kurulum tamam.

 1) LiDAR'i kalibre et (montaj acisi):
      idaws start          # baska bir terminalde
      idaws lidar          # pruvanin onundeki hedefin acisini oku

    Aci 0'dan sapiyorsa ros2/idaws_jetson/config/jetson_params.yaml
    icindeki yaw_offset_deg degerini duzelt ve tekrar derle:
      ./install.sh build

 2) Hotspot'u ac:
      idaws hotspot up
    Panel: http://10.42.0.1:5000  (SSID IDAWS-USV)
    Sifre ilk acilista uretilir: network/wifi_password
    Degistirmek icin: idaws hotspot password

 3) Acilista otomatik baslasin:
      idaws enable

 Gorev gonderme ve kontrol DEGISMEDI: SCR_USER1 ile parkur secimi,
 pymavlink ile arm/mod/hiz komutlari, ayni web paneli.
═══════════════════════════════════════════════════════════
EOM
        ;;
    *)
        red "Bilinmeyen adim: $1"
        echo "Kullanim: $0 [all|udev|service|build]"
        exit 1
        ;;
esac
