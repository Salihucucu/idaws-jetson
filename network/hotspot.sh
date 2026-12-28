#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# IDAWS — Jetson erişim noktası (hotspot) + internet paylaşımı
#
#   ./network/hotspot.sh up       hotspot'u ac
#   ./network/hotspot.sh down     kapat
#   ./network/hotspot.sh status   durumu goster
#   ./network/hotspot.sh password [YENI]   sifreyi degistir (bos: rastgele uret)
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
# Sifre depoda TUTULMAZ. Oncelik: IDAWS_WIFI_PASS > network/wifi_password.
PASS_FILE="${IDAWS_WIFI_PASS_FILE:-$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)/wifi_password}"
PASSWORD="${IDAWS_WIFI_PASS:-}"
if [ -z "$PASSWORD" ] && [ -r "$PASS_FILE" ]; then PASSWORD="$(cat "$PASS_FILE")"; fi
WIFI_IFACE="${IDAWS_WIFI_IFACE:-}"
BAND="${IDAWS_WIFI_BAND:-bg}"        # bg = 2.4 GHz (menzil), a = 5 GHz (hiz)
CHANNEL="${IDAWS_WIFI_CHANNEL:-6}"
CON_NAME="idaws-hotspot"
AP_IP="10.42.0.1"

red() { printf '\033[31m%s\033[0m\n' "$*"; }
grn() { printf '\033[32m%s\033[0m\n' "$*"; }
ylw() { printf '\033[33m%s\033[0m\n' "$*"; }

command -v nmcli >/dev/null || { red "nmcli yok — NetworkManager kurulu degil."; exit 1; }

profile_exists() { nmcli -t -f NAME connection show 2>/dev/null | grep -qx "$CON_NAME"; }

# WPA2 sifresi 8-63 karakter olmak zorunda.
check_password() {
    if [ "${#PASSWORD}" -lt 8 ] || [ "${#PASSWORD}" -gt 63 ]; then
        red "Hotspot sifresi 8-63 karakter olmali."; exit 1
    fi
}

generate_password() { od -An -N8 -tx1 /dev/urandom | tr -d ' \n'; }

save_password() {
    ( umask 077; printf '%s\n' "$PASSWORD" > "$PASS_FILE" ) \
        || { red "Sifre kaydedilemedi: $PASS_FILE"; exit 1; }
    # Servis root olarak yazarsa dosya klasorun sahibine ait kalsin.
    chown --reference="$(dirname "$PASS_FILE")" "$PASS_FILE" 2>/dev/null || true
}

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

    # Sifre tanimli degilse: calisan profilin sifresine dokunma (sahada panele
    # erisim kesilmesin); profil de yoksa rastgele bir sifre uret.
    PSK_ARGS=()
    if [ -z "$PASSWORD" ] && profile_exists; then
        ylw "Kayitli sifre yok, profildeki mevcut sifre korunuyor."
        ylw "Eski varsayilan sifre herkese acikti. Degistir: idaws hotspot password"
    else
        if [ -z "$PASSWORD" ]; then
            PASSWORD="$(generate_password)"
            save_password
            grn "Yeni hotspot sifresi uretildi: $PASS_FILE"
        fi
        check_password
        PSK_ARGS=(wifi-sec.psk "$PASSWORD")
    fi

    # Ayni profil varsa yeniden olusturma; ayarlari guncelle. Boylece elle
    # yapilan degisiklikler (kanal, sifre) her caliştirmada sifirlanmaz.
    if profile_exists; then
        grn "Mevcut profil guncelleniyor: $CON_NAME"
        nmcli connection modify "$CON_NAME" \
            connection.interface-name "$IFACE" \
            wifi.ssid "$SSID" \
            wifi.mode ap \
            wifi.band "$BAND" \
            wifi.channel "$CHANNEL" \
            wifi-sec.key-mgmt wpa-psk \
            "${PSK_ARGS[@]}" \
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
            "${PSK_ARGS[@]}" \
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
    # Servis ciktisi journal'a yazilir; sifre yalniz terminalde gosterilir.
    if [ -t 1 ] && [ -n "$PASSWORD" ]; then
        echo "  Sifre    : $PASSWORD"
    else
        echo "  Sifre    : $PASS_FILE"
    fi
    echo "  Arayuz   : $IFACE  ($BAND, kanal $CHANNEL)"
    echo "  Panel    : http://$AP_IP:5000"
    [ -n "$UPLINK" ] && [ "$UPLINK" != "$IFACE" ] \
        && echo "  Internet : $UPLINK uzerinden paylasiliyor"
    echo "════════════════════════════════════════════"
    ;;

# ══════════════════════════ PASSWORD ══════════════════════════
password)
    PASSWORD="${2:-$(generate_password)}"
    check_password
    if profile_exists; then
        nmcli connection modify "$CON_NAME" wifi-sec.key-mgmt wpa-psk wifi-sec.psk "$PASSWORD" \
            || { red "Profil guncellenemedi, sifre degismedi."; exit 1; }
    fi
    save_password
    grn "Yeni hotspot sifresi: $PASSWORD"
    echo "  Kaydedildi : $PASS_FILE"
    echo "  Hotspot acildiginda gecerli olur: idaws hotspot up"
    echo "  (Bagli cihazlar kopar, yeni sifreyle tekrar baglan.)"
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
    echo "Kullanim: $0 [up|down|status|password]"
    exit 1
    ;;
esac
