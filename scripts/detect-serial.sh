#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# IDAWS — seri cihaz kimliklerini listele
#
# udev kuralını daraltman gerektiğinde (aynı USB köprüsünden iki cihaz varsa)
# buradaki VID/PID/seri numarasını 99-idaws-serial.rules içine yaz.
#
#   ./scripts/detect-serial.sh
# ─────────────────────────────────────────────────────────────────────────────
set -uo pipefail

grn() { printf '\033[32m%s\033[0m\n' "$*"; }
ylw() { printf '\033[33m%s\033[0m\n' "$*"; }

found=0

echo "═══════════════════════════════════════════════════════════════"
echo " Bagli seri cihazlar"
echo "═══════════════════════════════════════════════════════════════"

for dev in /dev/ttyUSB* /dev/ttyACM*; do
    [ -e "$dev" ] || continue
    found=1

    # udevadm cihaz zincirini yukari dogru tarar; ilk bulunan degerler
    # cihazin kendisine aittir.
    info="$(udevadm info -q property -n "$dev" 2>/dev/null)"
    vid="$(sed -n 's/^ID_VENDOR_ID=//p'  <<<"$info" | head -1)"
    pid="$(sed -n 's/^ID_MODEL_ID=//p'   <<<"$info" | head -1)"
    ser="$(sed -n 's/^ID_SERIAL_SHORT=//p' <<<"$info" | head -1)"
    mdl="$(sed -n 's/^ID_MODEL=//p'      <<<"$info" | head -1)"
    ven="$(sed -n 's/^ID_VENDOR=//p'     <<<"$info" | head -1)"

    echo
    grn "  $dev"
    printf '    uretici    : %s\n' "${ven:-bilinmiyor}"
    printf '    model      : %s\n' "${mdl:-bilinmiyor}"
    printf '    VID:PID    : %s:%s\n' "${vid:-????}" "${pid:-????}"
    printf '    seri no    : %s\n' "${ser:-yok}"

    # Zaten bir IDAWS sembolik adi var mi?
    links="$(sed -n 's/^DEVLINKS=//p' <<<"$info" | tr ' ' '\n' | grep '/dev/idaws_' || true)"
    if [ -n "$links" ]; then
        printf '    IDAWS adi  : %s\n' "$(tr '\n' ' ' <<<"$links")"
    else
        ylw "    IDAWS adi  : YOK — udev kurali bu cihaza uymuyor"
    fi

    echo "    kural satiri:"
    if [ -n "$ser" ]; then
        echo "      SUBSYSTEM==\"tty\", ATTRS{idVendor}==\"$vid\", ATTRS{idProduct}==\"$pid\", ATTRS{serial}==\"$ser\", SYMLINK+=\"idaws_XXX\", MODE=\"0666\""
    else
        echo "      SUBSYSTEM==\"tty\", ATTRS{idVendor}==\"$vid\", ATTRS{idProduct}==\"$pid\", SYMLINK+=\"idaws_XXX\", MODE=\"0666\""
    fi
done

if [ "$found" -eq 0 ]; then
    echo
    ylw "  Hicbir seri cihaz bulunamadi."
    echo "  LiDAR ve Pixhawk USB kablolarini kontrol et, sonra tekrar calistir."
    exit 1
fi

echo
echo "═══════════════════════════════════════════════════════════════"
echo " Mevcut IDAWS adlari"
echo "═══════════════════════════════════════════════════════════════"
if ls /dev/idaws_* >/dev/null 2>&1; then
    ls -l /dev/idaws_*
else
    ylw "  Hicbiri kurulmamis — sudo ./install.sh udev  calistir."
fi
