# IDAWS Jetson — gerçek araç dağıtımı

TEKNOFEST 2026 İnsansız Deniz Aracı. Bu depo, [idaws](https://github.com/Salihucucu/idaws)
otonomi yığınını **gerçek tekneye** kurar: Slamtec LiDAR entegrasyonu, sabit
seri port adları, Jetson erişim noktası ve açılışta otomatik başlatma.

> Simülasyon bu depoda **yok**. Gazebo + ArduPilot SITL testleri idaws
> deposunda `./run-docker.sh` ile aynen çalışmaya devam eder.

## Kurulum

```bash
git clone https://github.com/Salihucucu/idaws-jetson.git
cd idaws-jetson
./install.sh
```

`install.sh` sırasıyla: bağımlılıkları kurar → `~/idaws_ws` altına **idaws**
deposunu klonlar → colcon ile derler → udev kurallarını ve systemd birimlerini
yerleştirir.

> **`sllidar_ros2` klonlanmaz.** Jetson'da zaten kurulu olduğu ve elle
> yönetildiği için üstüne yazılmıyor; kurulum sadece var mı diye bakıp yoksa
> uyarıyor. Kendi kopyanı `~/idaws_ws/src/sllidar_ros2` altına koy, sonra
> `./install.sh build`.

Ardından:

```bash
idaws hotspot up      # erişim noktasını aç
idaws start           # otonomi yığınını başlat
idaws enable          # açılışta otomatik başlasın
```

Panel: **http://10.42.0.1:5000** — SSID `IDAWS-USV`.

Hotspot şifresi depoda tutulmaz. İlk açılışta rastgele üretilir ve
`network/wifi_password` dosyasına yazılır. Değiştirmek için:

```bash
idaws hotspot password              # rastgele üret
idaws hotspot password YENI_SIFRE   # kendin belirle (8-63 karakter)
idaws hotspot up                    # yeni şifreyle yeniden aç
```

---

## Neyin değişmediği

Otonominin çalışma biçimine **dokunulmadı**. Sahada da simülasyondaki gibi:

| Konu | Nasıl |
|---|---|
| Görev gönderme | Pixhawk üzerindeki `SCR_USER1` parametresi (0 boşta, 5 gerçek görev, 10/15/20 test parkurları) |
| Parkur 3 renk kodu | `SCR_USER2` |
| Kontrol | `pymavlink_controller_node` — arm/mod/hız, RC override |
| Web paneli | Aynı arayüz: kamera, LiDAR, cost map, manuel kumanda, parkur butonları |
| Şartname kayıtları | `detect_*.mp4`, `lidar_*.mp4`, `costmap_*.mp4`, `mission_*.csv` |
| Node'lar | idaws deposundaki node'ların aynısı, aynı parametre isimleriyle |

Bu depo yalnızca **donanım katmanını** ekler.

---

## LiDAR zinciri

```
Slamtec LiDAR ──► sllidar_node ──► /scan_raw ──► scan_filter_node ──► /scan
                  (doğru baud)                   (hizalama, maske)      │
                                                                        ▼
                                         collision_avoidance, lidar_logger, web_ui
                                                  (değişmedi — hâlâ /scan dinliyor)
```

Araya giren `scan_filter_node` üç somut saha sorununu çözer:

**1. Montaj açısı.** LiDAR gövdeye asla tam pruva hizasında oturmaz. Otonomi
"+x ileri" varsayar; 15°'lik bir montaj hatası aracı engelin yanlış tarafından
döndürür. `yaw_offset_deg` bunu düzeltir.

**2. Kendi teknesini görmesi.** 360° tarayıcı direği, anteni, kamera kulesini
görür. Bu sabit dönüşler `collision_avoidance` için 0.3 m'de duran kalıcı bir
engeldir ve araç hiç hareket etmez. `blind_sectors_deg` o açıları maskeler.

**3. Su yansımaları.** Yakın mesafede sahte nokta üretirler; `range_min` ile
atılır.

### Kalibrasyon

Tekne suda dururken, pruvanın **tam önüne** 2–3 m mesafeye bir duba koy:

```bash
idaws lidar
```

Çıktıdaki "en yakın yön" açısını oku. `0°` değilse
`ros2/idaws_jetson/config/jetson_params.yaml` içindeki `yaw_offset_deg`
değerini bu açının **tersi** yap, sonra `./install.sh build`.

Aynı komut, araç boştayken sabit duran dönüşleri de gösterir — onların açılarını
`blind_sectors_deg` listesine `"165:195"` biçiminde yaz.

### LiDAR modeli

Varsayılan **A1**. Farklı model kullanıyorsan baud hızı da değişir; model adını
vermen yeterli, tablo `jetson_launch.py` içinde:

```bash
IDAWS_LIDAR=s1 idaws start
# a1 a2m7 a2m8 a2m12 a3 c1 s1 s2 s3 t1
```

> idaws deposundaki `idaws_launch.py` baud'u 115200'e sabitliyor. A3/S1 (256000)
> veya S2/S3 (1000000) takarsan orada LiDAR hiç açılmaz — bu depodaki
> `jetson_launch.py` doğru değeri seçer.

---

## Motor testi — suya indirmeden önce

```bash
idaws motor --list      # sadece çıkış haritası, motor DÖNMEZ
idaws motor             # tam dizi, soru-cevaplı kontrol listesi
```

Karadayken tüm itki zincirini sınar: `pymavlink → Pixhawk → mikser → ESC →
motor`. Otonominin gerçekte kullandığı yolu (RC override) kullanır, yani
"testte çalıştı ama otonomide çalışmadı" boşluğu kalmaz.

Her adımda `SERVO_OUTPUT_RAW` okunup beklenen yönle karşılaştırılır, ayrıca
gözle doğrulama sorulur — çünkü PWM'in doğru olması pervanenin doğru yönde
döndüğünü kanıtlamaz:

```
▶ ILERI        SOL 1595 (+95)   SAG 1595 (+95)
  Iki pervane de ILERI mi itiyor (hava akisi kica dogru)? [e/h]
```

Dizi: ileri → geri → sağa dönüş → sola dönüş → yalnız sol → yalnız sağ.
Sonunda sorunları ve **hangi parametreyi değiştireceğini** yazar (ters dönen
motor için `SERVOn_REVERSED`, sol/sağ takas için `SERVOn_FUNCTION`).

Tezgahta GPS kilidi olmadığından ARM genelde reddedilir:

```bash
idaws motor --relax-arming    # ARMING_CHECK geçici 0, test sonunda geri yazılır
```

> **Güvenlik.** Pervaneler döner. Pervaneleri sök ya da tekneyi sabitle.
> Fırçasız motorlar susuz çalışırken ısınır — varsayılan gaz %25, adım süresi
> 2 sn. Ctrl-C her an motorları nötrleyip DISARM eder; `--dry-run` hiçbir
> motor komutu göndermeden tüm kontrolleri yapar.

### Bu test ne yakaladı

İlk çalıştırmada dümen komutunun motorlara **hiç ulaşmadığı** ortaya çıktı.
`pymavlink_controller_node` dümeni RC kanal 4'e yazıyordu; ArduPilot Rover
dümeni `RCMAP_ROLL` kanalından (ch1) okur ve **ch4'ü hiç kullanmaz**. Otopilot
hata vermiyor, komutu sessizce yok sayıyordu — araç yalnızca düz gidiyordu.

SITL ölçümü:

| Gönderilen | SOL | SAG |
|---|---|---|
| ch4 = 1700 (eski kod) | 1500 | 1500 |
| ch1 = 1700 | 1680 | 1320 |

Düzeltme idaws deposunda; bu araç kanal numaralarını otopilottan okuduğu için
(`RCMAP_ROLL`, `RCMAP_THROTTLE`) farklı kurulumlarda da doğru çalışır.

---

## Seri portlar

`/dev/ttyUSB0` ve `/dev/ttyUSB1` numaraları çekirdeğin cihazları görme sırasına
göre dağıtılır. Jetson'ı bir kez LiDAR takılıyken açarsan LiDAR `ttyUSB0` olur;
telemetri modemi bir sonraki açılışta önce enumerate edilirse numaralar yer
değiştirir ve otonomi LiDAR yerine modeme bağlanır. **Belirtisi bir hata mesajı
değil, sessizce boş kalan bir `/scan` topic'idir.**

udev kuralları sabit ad verir:

| Ad | Cihaz |
|---|---|
| `/dev/idaws_lidar` — ayrıca `/dev/rplidar` | Slamtec LiDAR |
| `/dev/idaws_pixhawk` | Pixhawk |
| `/dev/idaws_json` | Telemetri / JSON seri hattı |

### USB izni

Kurallar portu `MODE="0666"` ile açıyor, yani **izin işi bir kez halloluyor**.
Varsayılan davranışta `/dev/ttyUSB*` yalnız root ve `dialout` grubuna açık olur;
her takışta ya da her yeniden başlatmada `sudo chmod 666 /dev/ttyUSB0` demek
gerekir, yoksa `sllidar_node` porta erişemez.

`/dev/rplidar` adı da veriliyor — Slamtec'in `scripts/rplidar.rules` dosyasının
kullandığı ad bu. Yani `sllidar_ros2` içindeki `create_udev_rules.sh`'i ayrıca
çalıştırmana gerek yok, örnek launch dosyaları da olduğu gibi çalışır.

Bir ad oluşmadıysa cihaz kimliğini gör ve kuralı daralt:

```bash
idaws serial
```

---

## Hotspot ve internet

Jetson kendi Wi-Fi ağını açar; panel o ağdan erişilir. İnternet paylaşımı
NetworkManager'ın `shared` moduyla yapılır: Jetson'ın **varsayılan rotası**
hangi arayüzdeyse (ethernet, USB LTE modem) internet oradan hotspot
istemcilerine NAT'lanır.

```bash
idaws hotspot up|down|status
```

> Jetson'da **tek** Wi-Fi arayüzü varsa ve onu AP yaptıysan paylaşılacak
> internet kalmaz. Hotspot yine çalışır, panel yine açılır — sadece
> istemciler internete çıkamaz. İnternet de gerekiyorsa ethernet kablosu veya
> USB LTE modem tak.

Ayarlar ortam değişkenleriyle değişir:

```bash
IDAWS_SSID=EZEL IDAWS_WIFI_PASS=... IDAWS_WIFI_BAND=a ./network/hotspot.sh up
```

Wi-Fi donanımı AP modunu desteklemiyorsa (`iw list` çıktısında `* AP` yoksa)
harici USB Wi-Fi adaptörü gerekir.

---

## Komutlar

```
idaws start          otonomi yığınını başlat (Ctrl-C ile dur)
idaws stop           durdur — node'lara SIGINT gider, mp4 kayıtları düzgün kapanır
idaws status         node'lar, portlar, hotspot, panel adresi
idaws logs           servis loglarını izle
idaws lidar          LiDAR teşhisi — zincirin nerede koptuğunu söyler
idaws motor          motor/itki testi — suya indirmeden önce
idaws serial         bağlı seri cihazların VID/PID/seri numaraları
idaws hotspot ...    up | down | status
idaws enable         açılışta otomatik başlat
idaws update         idaws + sllidar depolarını güncelle ve yeniden derle
idaws recordings     şartname teslim dosyalarını listele
```

`idaws stop` neden `pkill -9` değil: node'lar SIGINT'te `destroy_node()`
çalıştırıp `VideoWriter.release()` çağırıyor. Sert öldürülürlerse mp4'ün
`moov` atom'u yazılmaz ve **teslim dosyaları oynatılamaz** hâlde kalır.

---

## Depo düzeni

```
ros2/idaws_jetson/         ROS 2 paketi (workspace'e symlink'lenir)
  launch/jetson_launch.py    saha launch'ı — model tablosu + scan_filter
  config/jetson_params.yaml  gerçek donanım parametreleri
  idaws_jetson/              scan_filter_node
  test/                      hizalama testleri
udev/                      sabit seri port kuralları
network/                   hotspot betiği + systemd birimi
systemd/                   otonomi servisi
scripts/                   run-stack, lidar-check, detect-serial
install.sh                 kurulum
idaws                      saha komut satırı
```

`ros2/idaws_jetson` workspace'e **symlink** edilir; burada yaptığın düzenleme
doğrudan derlemeye yansır, iki kopya arasında "hangisi güncel" karmaşası olmaz.

---

## Testler

```bash
source /opt/ros/humble/setup.bash
python3 -m pytest ros2/idaws_jetson/test/ -v
```

Testler LiDAR hizalama matematiğini sabitliyor. `yaw_offset` ve `mirror` birlikte
kullanıldığında dönme yönü sessizce ters çevrilebiliyor; sonucu aracın engelin
yanlış tarafından dönmesi oluyor — kodu okuyarak fark edilmesi zor bir hata.

---

## Sık karşılaşılanlar

| Belirti | Sebep |
|---|---|
| `/scan` boş, hata yok | LiDAR portu yanlış cihaza bağlanmış → `idaws serial` |
| LiDAR dönüyor ama veri yok | Baud yanlış → `IDAWS_LIDAR=<model> idaws start` |
| Araç hiç hareket etmiyor | Gövde kendini görüyor → `blind_sectors_deg` |
| Engelin yanlış tarafından dönüyor | `yaw_offset_deg` kalibre edilmemiş |
| Panel açılmıyor | `idaws hotspot status`, sonra `idaws status` |
| Kamera görüntüsü yok | `web_ui_node.video_source` **`ros`** olmalı; `device` seçilirse yolo ile aynı `/dev/video0`'ı açmaya çalışır ve ikisinden biri kamerayı hiç alamaz |
| mp4 açılmıyor | Yığın `kill -9` ile durdurulmuş → `idaws stop` kullan |
| Araç dönmüyor, hep düz gidiyor | Dümen kanalı → `idaws motor --list` ile `RCMAP_ROLL`'u doğrula |
| Motor testi ARM edemiyor | Tezgahta GPS yok → `idaws motor --relax-arming` |

---

## Yarışma notu

Şartname 4.1 uyarınca yarış turunda yer istasyonuna **görüntü aktarımı yasak**.
Web panelindeki kamera akışı geliştirme ve test içindir; yarış turunda hotspot'u
kapat (`idaws hotspot down`) veya paneli kullanma. Otonomi hotspot olmadan da
tam çalışır — panel yalnızca izleme arayüzüdür.
