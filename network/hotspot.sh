#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# IDAWS — Jetson erişim noktası (hotspot) + internet paylaşımı
#
#   ./network/hotspot.sh up       hotspot'u ac
#   ./network/hotspot.sh down     kapat
#   ./network/hotspot.sh status   durumu goster
#
# Panele baglanmak icin telefondan/dizustunden IDAWS-USV agina gir, sonra:
#   http://10.42.0.1:5000    (veya http://idaws.local:5000)
#
# INTERNET PAYLASIMI
# NetworkManager'in `ipv4.method shared` modu hotspot'a hem DHCP hem NAT verir:
# Jetson'in VARSAYILAN ROTASI hangi arayuzdeyse (ethernet, USB modem, LTE
# donanma) internet oradan hotspot istemcilerine aktarilir. Jetson'da tek bir
# Wi-Fi arayuzu varsa ve onu AP yaptiysan paylasilacak internet KALMAZ —
# hotspot yine calisir, panel yine acilir, sadece istemciler internete cikamaz.
# ─────────────────────────────────────────────────────────────────────────────
set -uo pipefail

SSID="${IDAWS_SSID:-IDAWS-USV}"
PASSWORD="${IDAWS_WIFI_PASS:-idaws2026}"
WIFI_IFACE="${IDAWS_WIFI_IFACE:-}"
BAND="${IDAWS_WIFI_BAND:-bg}"        # bg = 2.4 GHz (menzil), a = 5 GHz (hiz)
CHANNEL="${IDAWS_WIFI_CHANNEL:-6}"
CON_NAME="idaws-hotspot"
AP_IP="10.42.0.1"

red() { printf '\033[31m%s\033[0m\n' "$*"; }
grn() { printf '\033[32m%s\033[0m\n' "$*"; }
ylw() { printf '\033[33m%s\033[0m\n' "$*"; }

command -v nmcli >/dev/null || { red "nmcli yok — NetworkManager kurulu degil."; exit 1; }

# ─── Wi-Fi arayuzunu bul ───
detect_wifi() {
    [ -n "$WIFI_IFACE" ] && { echo "$WIFI_IFACE"; return; }
    nmcli -t -f DEVICE,TYPE device status 2>/dev/null \
        | awk -F: '$2=="wifi"{print $1; exit}'
}

# ─── Varsayilan rotanin cikis arayuzu (internet kaynagi) ───
uplink_iface() { ip route show default 2>/dev/null | awk '/^default/{print $5; exit}'; }

case "${1:-up}" in

# ═════════════════════════════ UP ═════════════════════════════
up)
    IFACE="$(detect_wifi)"
    if [ -z "$IFACE" ]; then
        red "Wi-Fi arayuzu bulunamadi."
        echo "  nmcli device status  ile kontrol et."
        echo "  Adi farkliysa: IDAWS_WIFI_IFACE=wlP1p1s0 $0 up"
        exit 1
    fi

    UPLINK="$(uplink_iface)"
    if [ -z "$UPLINK" ]; then
        ylw "Varsayilan rota yok — hotspot acilacak ama internet PAYLASILAMAZ."
        ylw "Panel yine calisir: http://$AP_IP:5000"
    elif [ "$UPLINK" = "$IFACE" ]; then
        ylw "Internet su an $IFACE uzerinden geliyor; ayni arayuz AP olacagi icin"
        ylw "baglanti kesilecek. Internet de gerekiyorsa Jetson'a ethernet kablosu"
        ylw "veya USB LTE modem tak, sonra bu betigi tekrar calistir."
    else
        grn "Internet kaynagi: $UPLINK — hotspot istemcilerine NAT ile aktarilacak."
    fi

    # Ayni profil varsa yeniden olusturma; ayarlari guncelle. Boylece elle
    # yapilan degisiklikler (kanal, sifre) her caliştirmada sifirlanmaz.
    if nmcli -t -f NAME connection show 2>/dev/null | grep -qx "$CON_NAME"; then
        grn "Mevcut profil guncelleniyor: $CON_NAME"
        nmcli connection modify "$CON_NAME" \
            connection.interface-name "$IFACE" \
            wifi.ssid "$SSID" \
            wifi.mode ap \
            wifi.band "$BAND" \
            wifi.channel "$CHANNEL" \
            wifi-sec.key-mgmt wpa-psk \
            wifi-sec.psk "$PASSWORD" \
            ipv4.method shared \
            ipv4.addresses "$AP_IP/24" \
            connection.autoconnect yes \
            connection.autoconnect-priority 100
    else
        grn "Hotspot profili olusturuluyor: SSID=$SSID  arayuz=$IFACE"
        nmcli connection add \
            type wifi \
            ifname "$IFACE" \
            con-name "$CON_NAME" \
            autoconnect yes \
            ssid "$SSID" \
            -- \
            wifi.mode ap \
            wifi.band "$BAND" \
            wifi.channel "$CHANNEL" \
            wifi-sec.key-mgmt wpa-psk \
            wifi-sec.psk "$PASSWORD" \
            ipv4.method shared \
            ipv4.addresses "$AP_IP/24" \
            || { red "Profil olusturulamadi."; exit 1; }
        # autoconnect-priority ayri set edilir: `connection add` bu ozelligi
        # -- ayiracindan sonra kabul etmiyor.
        nmcli connection modify "$CON_NAME" connection.autoconnect-priority 100
    fi

    grn "Hotspot aktiflestiriliyor..."
    if ! nmcli connection up "$CON_NAME"; then
        red "Hotspot acilamadi."
        echo "  Olasi sebep: Wi-Fi donanimi AP modunu desteklemiyor."
        echo "  Kontrol et:  iw list | grep -A6 'Supported interface modes'"
        echo "  Listede '* AP' gorunmuyorsa harici USB Wi-Fi adaptoru gerekir."
        exit 1
    fi

    echo
    echo "════════════════════════════════════════════"
    echo "  IDAWS Hotspot aktif"
    echo "  SSID     : $SSID"
    echo "  Sifre    : $PASSWORD"
    echo "  Arayuz   : $IFACE  ($BAND, kanal $CHANNEL)"
    echo "  Panel    : http://$AP_IP:5000"
    [ -n "$UPLINK" ] && [ "$UPLINK" != "$IFACE" ] \
        && echo "  Internet : $UPLINK uzerinden paylasiliyor"
    echo "════════════════════════════════════════════"
    ;;

# ════════════════════════════ DOWN ════════════════════════════
down)
    grn "Hotspot kapatiliyor..."
    nmcli connection down "$CON_NAME" 2>/dev/null || true
    # Profil SILINMIYOR: silinirse yeniden acmak icin tum ayarlar bastan
    # kurulur ve autoconnect kaybolur. Tamamen kaldirmak icin:
    #   nmcli connection delete idaws-hotspot
    grn "Kapatildi. (Profil duruyor — '$0 up' ile hemen geri acilir.)"
    ;;

# ═══════════════════════════ STATUS ═══════════════════════════
status)
    if nmcli -t -f NAME,DEVICE connection show --active 2>/dev/null | grep -q "^$CON_NAME:"; then
        DEV="$(nmcli -t -f NAME,DEVICE connection show --active | awk -F: -v c="$CON_NAME" '$1==c{print $2}')"
        grn "Hotspot AKTIF  (arayuz $DEV)"
        echo "  SSID  : $(nmcli -g 802-11-wireless.ssid connection show "$CON_NAME")"
        echo "  IP    : $(ip -4 -br addr show "$DEV" 2>/dev/null | awk '{print $3}')"
        echo "  Panel : http://$AP_IP:5000"
        UPLINK="$(uplink_iface)"
        if [ -n "$UPLINK" ] && [ "$UPLINK" != "$DEV" ]; then
            echo "  Internet paylasimi: $UPLINK"
        else
            ylw "  Internet paylasimi: YOK (varsayilan rota bulunamadi)"
        fi
        echo
        echo "  Bagli istemciler:"
        ip neigh show dev "$DEV" 2>/dev/null | grep -v FAILED || echo "    (henuz yok)"
    else
        ylw "Hotspot kapali."
        echo "  Acmak icin: $0 up"
    fi
    ;;

*)
    red "Bilinmeyen komut: ${1:-}"
    echo "Kullanim: $0 [up|down|status]"
    exit 1
    ;;
esac
