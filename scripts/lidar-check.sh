#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# IDAWS — LiDAR teshis
#
# Zincirin hangi halkasinda koptugunu sirayla soyler:
#   USB cihaz → udev adi → sllidar_node → /scan_raw → scan_filter → /scan
#
#   ./scripts/lidar-check.sh
# ─────────────────────────────────────────────────────────────────────────────
set -uo pipefail

IDAWS_WS="${IDAWS_WS:-$HOME/idaws_ws}"

red() { printf '\033[31m✗ %s\033[0m\n' "$*"; }
grn() { printf '\033[32m✓ %s\033[0m\n' "$*"; }
ylw() { printf '\033[33m! %s\033[0m\n' "$*"; }

fail=0

echo "═══════════════════════════════════════════════════════════"
echo " IDAWS LiDAR teshis"
echo "═══════════════════════════════════════════════════════════"
echo

# ─── 1. USB ───
echo "1) USB cihazi"
if lsusb 2>/dev/null | grep -qiE "10c4:ea60|10c4:ea71|Silicon Labs|CP210"; then
    grn "Silicon Labs USB-seri koprusu gorunuyor"
    lsusb | grep -iE "10c4|Silicon Labs" | sed 's/^/     /'
else
    red "Slamtec LiDAR'in USB koprusu gorunmuyor"
    echo "     LiDAR'in USB kablosunu ve guc beslemesini kontrol et."
    echo "     Tarayici basligi DONMELI — donmuyorsa besleme yetersizdir."
    fail=1
fi
echo

# ─── 2. udev ───
echo "2) Sabit port adi"
if [ -e /dev/idaws_lidar ]; then
    grn "/dev/idaws_lidar → $(readlink -f /dev/idaws_lidar)"
    if [ -r /dev/idaws_lidar ] && [ -w /dev/idaws_lidar ]; then
        grn "okuma/yazma izni var"
    else
        red "izin yok — kullaniciyi dialout grubuna ekle:"
        echo "     sudo usermod -aG dialout \$USER   (sonra oturumu kapat-ac)"
        fail=1
    fi
else
    red "/dev/idaws_lidar yok"
    echo "     udev kurali kurulu mu?  ls /etc/udev/rules.d/99-idaws-serial.rules"
    echo "     Cihaz kimligini gor  :  ./scripts/detect-serial.sh"
    fail=1
fi
echo

# ─── 3. ROS tarafi ───
echo "3) ROS 2 topic'leri"
if [ ! -f "$IDAWS_WS/install/setup.bash" ]; then
    ylw "workspace derlenmemis ($IDAWS_WS) — ROS kontrolleri atlaniyor"
    exit $fail
fi
# ROS setup betikleri tanimsiz degiskene dokunuyor — `set -u` gecici kapali.
set +u
# shellcheck disable=SC1091
source /opt/ros/humble/setup.bash
# shellcheck disable=SC1091
source "$IDAWS_WS/install/setup.bash"
set -u

if ! pgrep -f sllidar_node >/dev/null 2>&1; then
    ylw "sllidar_node calismiyor — once yigini baslat: idaws start"
    exit $fail
fi
grn "sllidar_node calisiyor"

check_hz() {
    local topic="$1" label="$2"
    echo "   $label ($topic) olculuyor, 6 sn..."
    local out
    out="$(timeout 8 ros2 topic hz "$topic" --window 20 2>&1 | grep -m1 'average rate' || true)"
    if [ -n "$out" ]; then
        grn "$label: $(sed 's/.*average rate: //' <<<"$out") Hz"
        return 0
    fi
    red "$label: veri gelmiyor"
    return 1
}

check_hz /scan_raw "ham tarama" || { fail=1; echo "     sllidar_node loglarina bak: baud hatasi olabilir (idaws logs)"; }
check_hz /scan     "filtreli tarama" || { fail=1; echo "     scan_filter_node calisiyor mu? (idaws status)"; }

echo
echo "4) Tarama icerigi"
sample="$(timeout 10 ros2 topic echo /scan --once 2>/dev/null || true)"
if [ -z "$sample" ]; then
    red "/scan'den ornek alinamadi"
    fail=1
else
    # Ornek metni ortam degiskeniyle geciyoruz: `python3 - <<'PY' <<<"$sample"`
    # yazilsaydi iki stdin yonlendirmesinden sonuncusu kazanir ve betigin
    # kendisi yerine ornek metin yorumlayiciya giderdi.
    SCAN_SAMPLE="$sample" python3 - <<'PY'
import os, math, re
txt = os.environ['SCAN_SAMPLE']
def num(key):
    m = re.search(rf'^{key}:\s*([-\d.einf]+)', txt, re.M)
    return float(m.group(1)) if m else None
body = txt.split('ranges:', 1)
vals = []
if len(body) > 1:
    for tok in re.findall(r'-?[\d.]+(?:e[-+]?\d+)?|\.inf|inf|nan', body[1].split('intensities:')[0]):
        try:
            vals.append(float(tok.replace('.inf', 'inf')))
        except ValueError:
            pass
finite = [v for v in vals if math.isfinite(v)]
print(f"     toplam isin      : {len(vals)}")
print(f"     gecerli olcum    : {len(finite)}")
if finite:
    print(f"     en yakin engel   : {min(finite):.2f} m")
    print(f"     en uzak olcum    : {max(finite):.2f} m")
    amin, ainc = num('angle_min'), num('angle_increment')
    if amin is not None and ainc:
        i = min(range(len(vals)), key=lambda k: vals[k] if math.isfinite(vals[k]) else 1e9)
        print(f"     en yakin yon     : {math.degrees(amin + i * ainc):+.1f}°  (0° = pruva)")
        print()
        print("     Pruvanin TAM onune bir hedef koyup bu acinin 0'a yakin")
        print("     olmasi gerekir. Degilse jetson_params.yaml icindeki")
        print("     scan_filter_node.yaw_offset_deg degerini bu acinin")
        print("     TERSI olacak sekilde ayarla.")
else:
    print("     UYARI: hicbir gecerli olcum yok — tum isinlar maskeli olabilir.")
    print("     jetson_params.yaml icindeki blind_sectors_deg ve range_min'i kontrol et.")
PY
fi

echo
if [ "$fail" -eq 0 ]; then
    grn "LiDAR zinciri saglikli."
else
    red "Zincirde kopukluk var — yukaridaki adimlari izle."
fi
exit $fail
