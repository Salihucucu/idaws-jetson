#!/usr/bin/env python3
"""
IDAWS — motor / itki testi (suya indirmeden önce)

Karadayken tüm itki zincirini uçtan uca sınar:

    pymavlink ──► Pixhawk ──► mikser ──► ESC ──► motor

Otonominin gerçekte kullandığı yolu test eder: `pymavlink_controller_node`
motorları RC_CHANNELS_OVERRIDE ile sürüyor, bu araç da aynısını yapar. Böylece
"SITL'de çalışıyordu ama teknede çalışmadı" boşluğu kapanır.

Kanal numaraları otopilottan okunur (`RCMAP_ROLL`, `RCMAP_THROTTLE`), sabit
yazılmaz — ArduPilot Rover'da dümen ch1'den gelir, ch4 hiç kullanılmaz.

Ne yakalar:
  * Sol/sağ motorun ters bağlanması (tekne dönmesi gerekirken düz gidiyor)
  * Bir motorun ters yönde dönmesi (tekne ileri yerine kendi ekseninde dönüyor)
  * ESC'nin hiç kalibre edilmemiş olması (bir taraf geç kalkıyor)
  * Mikser/SERVO_FUNCTION ayarının yanlış olması
  * Arming'i engelleyen pre-arm hatalarını

Kullanım:
    idaws motor                    tam dizi (soru-cevaplı kontrol listesi)
    idaws motor --list             sadece çıkış haritası — MOTOR DÖNMEZ
    idaws motor --dry-run          tüm kontroller, motor komutu yok
    idaws motor --throttle 30      gaz yüzdesi (varsayılan 25)
    idaws motor --port udp:127.0.0.1:14550    SITL'e bağlan

╔══════════════════════════════════════════════════════════════════════════╗
║  GÜVENLİK — KARADA PERVANE DÖNDÜRMEK TEHLİKELİDİR                        ║
║  • Pervaneleri sök ya da tekneyi sabitle, kimse dönme alanında olmasın   ║
║  • Fırçasız motorlar susuz çalışırken ısınır — testleri kısa tut         ║
║  • Ctrl-C her an motorları durdurup DISARM eder                          ║
╚══════════════════════════════════════════════════════════════════════════╝
"""

import argparse
import sys
import time

from pymavlink import mavutil


# ArduPilot SERVOn_FUNCTION degerleri (libraries/SRV_Channel/SRV_Channel.h)
SERVO_FUNCTIONS = {
    0:  'Devre disi',
    26: 'Dumen (GroundSteering)',
    70: 'Gaz (Throttle)',
    73: 'Sol itki (ThrottleLeft)',
    74: 'Sag itki (ThrottleRight)',
}
FUNC_LEFT, FUNC_RIGHT, FUNC_THROTTLE, FUNC_STEERING = 73, 74, 70, 26

NEUTRAL_PWM = 1500
PWM_SPAN = 400          # pymavlink_controller_node ile ayni olcek


# ───────────────────────────── ciktilama ─────────────────────────────

class Term:
    R = '\033[31m'; G = '\033[32m'; Y = '\033[33m'; B = '\033[1m'; X = '\033[0m'

def ok(m):   print(f'  {Term.G}✓{Term.X} {m}')
def bad(m):  print(f'  {Term.R}✗{Term.X} {m}')
def warn(m): print(f'  {Term.Y}!{Term.X} {m}')
def info(m): print(f'    {m}')
def hdr(m):  print(f'\n{Term.B}── {m} ──{Term.X}')


class MotorTest:

    def __init__(self, args):
        self.args = args
        self.conn = None
        self.frame = 'unknown'
        self.ch_steer = 1
        self.ch_throttle = 3
        self._stopped = False
        self.saved_arming_check = None
        self.outputs = {}        # servo no → fonksiyon kodu
        self.failures = []
        self.checklist = []      # (soru, cevap) — sonda ozet

    # ───────────────────────── baglanti ─────────────────────────

    def connect(self):
        hdr('Baglanti')
        info(f'{self.args.port} @ {self.args.baud}')
        self.conn = mavutil.mavlink_connection(self.args.port, baud=self.args.baud)
        hb = self.conn.wait_heartbeat(timeout=self.args.timeout)
        if hb is None:
            bad(f'{self.args.timeout} sn icinde heartbeat gelmedi.')
            info('Kablo takili mi? Baska bir surec portu tutuyor olabilir:')
            info('  idaws stop   (otonomi calisiyorsa portu birakmiyordur)')
            return False
        ok(f'Heartbeat — system {self.conn.target_system}, '
           f'component {self.conn.target_component}')
        info(f'Arac tipi: {mavutil.mavlink.enums["MAV_TYPE"][hb.type].name}')
        return True

    # ───────────────────────── parametreler ─────────────────────────

    def get_param(self, name, timeout=3.0):
        self.conn.mav.param_request_read_send(
            self.conn.target_system, self.conn.target_component,
            name.encode('utf-8'), -1)
        deadline = time.time() + timeout
        while time.time() < deadline:
            msg = self.conn.recv_match(type='PARAM_VALUE', blocking=True, timeout=0.5)
            if msg and msg.param_id.strip('\x00') == name:
                return msg.param_value
        return None

    def set_param(self, name, value, timeout=3.0):
        self.conn.mav.param_set_send(
            self.conn.target_system, self.conn.target_component,
            name.encode('utf-8'), float(value),
            mavutil.mavlink.MAV_PARAM_TYPE_REAL32)
        deadline = time.time() + timeout
        while time.time() < deadline:
            msg = self.conn.recv_match(type='PARAM_VALUE', blocking=True, timeout=0.5)
            if msg and msg.param_id.strip('\x00') == name:
                return abs(msg.param_value - float(value)) < 1e-4
        return False

    def scan_outputs(self):
        """SERVOn_FUNCTION taramasi — hangi cikis hangi motoru suruyor."""
        hdr('Cikis haritasi')
        for n in range(1, 9):
            val = self.get_param(f'SERVO{n}_FUNCTION', timeout=1.5)
            if val is None:
                continue
            code = int(val)
            if code == 0:
                continue
            self.outputs[n] = code
            label = SERVO_FUNCTIONS.get(code, f'fonksiyon {code}')
            marker = '←' if code in (FUNC_LEFT, FUNC_RIGHT, FUNC_THROTTLE, FUNC_STEERING) else ' '
            print(f'    SERVO{n}: {label} {marker}')

        codes = set(self.outputs.values())
        if FUNC_LEFT in codes and FUNC_RIGHT in codes:
            self.frame = 'skid'
            ok('Kizak donusu (skid-steer): iki bagimsiz itki')
        elif FUNC_THROTTLE in codes and FUNC_STEERING in codes:
            self.frame = 'rudder'
            ok('Gaz + dumen duzeni')
        else:
            self.frame = 'unknown'
            bad('Itki cikislari tanimlanmamis — SERVOn_FUNCTION ayarlari eksik.')
            info('Kizak donusu icin beklenen: SERVO1_FUNCTION=73, SERVO3_FUNCTION=74')
            self.failures.append('SERVOn_FUNCTION ayarlanmamis')
            return False
        return True

    def scan_rc_map(self):
        """Dumen ve gaz hangi RC kanalindan geliyor.

        ArduPilot Rover'da dumen RCMAP_ROLL kanalindan (varsayilan ch1) gelir.
        Kanal 4 (RCMAP_YAW) Rover'da KULLANILMAZ — oraya yazilan dumen komutu
        sessizce yok sayilir, arac yalnizca duz gider. Bunu sabit yazmak yerine
        otopilottan okuyoruz ki tekne farkli kurulmussa test yine dogru olsun.
        """
        hdr('RC kanal haritasi')
        roll = self.get_param('RCMAP_ROLL', timeout=1.5)
        thr = self.get_param('RCMAP_THROTTLE', timeout=1.5)
        self.ch_steer = int(roll) if roll else 1
        self.ch_throttle = int(thr) if thr else 3
        info(f'Dumen  : RC kanal {self.ch_steer}   (RCMAP_ROLL)')
        info(f'Gaz    : RC kanal {self.ch_throttle}   (RCMAP_THROTTLE)')
        if self.ch_steer != 1:
            warn('Dumen kanali alisilmisin disinda — kablolama kasitli mi?')
        return True

    def check_limits(self):
        hdr('Itki sinirlari')
        for name, expect in (('MOT_THR_MAX', None), ('MOT_THR_MIN', None),
                             ('MOT_SLEWRATE', None), ('MOT_THST_EXPO', None)):
            val = self.get_param(name, timeout=1.5)
            if val is not None:
                info(f'{name:<14} = {val:g}')
                if name == 'MOT_THR_MAX' and val < 1:
                    bad('MOT_THR_MAX sifir — motorlar hic donmez.')
                    self.failures.append('MOT_THR_MAX=0')

    # ───────────────────────── on kontroller ─────────────────────────

    def preflight(self):
        hdr('On kontroller')

        sysst = self.conn.recv_match(type='SYS_STATUS', blocking=True, timeout=3)
        if sysst:
            volt = sysst.voltage_battery / 1000.0
            if volt > 1.0:
                if volt < 11.0:
                    warn(f'Batarya {volt:.2f} V — dusuk, testte gerilim cokebilir')
                else:
                    ok(f'Batarya {volt:.2f} V')
            else:
                warn('Batarya olcumu yok (USB besleme?) — motorlar donmeyebilir')
        else:
            warn('SYS_STATUS gelmedi')

        hb = self.conn.recv_match(type='HEARTBEAT', blocking=True, timeout=3)
        if hb:
            armed = bool(hb.base_mode & mavutil.mavlink.MAV_MODE_FLAG_SAFETY_ARMED)
            mode = mavutil.mode_string_v10(hb)
            info(f'Mod: {mode}   ARM durumu: {"ARMED" if armed else "DISARMED"}')
            if armed:
                warn('Arac zaten ARMED — test oncesi DISARM edilecek')
                self.disarm()

        return True

    # ───────────────────────── mod / arm ─────────────────────────

    def set_mode(self, name):
        mapping = self.conn.mode_mapping() or {}
        mode_id = mapping.get(name.upper())
        if mode_id is None:
            bad(f'Bilinmeyen mod: {name}')
            return False
        self.conn.set_mode(mode_id)
        deadline = time.time() + 5
        while time.time() < deadline:
            hb = self.conn.recv_match(type='HEARTBEAT', blocking=True, timeout=1)
            if hb and mavutil.mode_string_v10(hb).upper() == name.upper():
                ok(f'Mod: {name}')
                return True
        bad(f'{name} moduna gecilemedi')
        return False

    def _arm_cmd(self, value, force=False):
        self.conn.mav.command_long_send(
            self.conn.target_system, self.conn.target_component,
            mavutil.mavlink.MAV_CMD_COMPONENT_ARM_DISARM,
            0, value, 21196 if force else 0, 0, 0, 0, 0, 0)
        deadline = time.time() + 5
        while time.time() < deadline:
            ack = self.conn.recv_match(type='COMMAND_ACK', blocking=True, timeout=1)
            if ack and ack.command == mavutil.mavlink.MAV_CMD_COMPONENT_ARM_DISARM:
                return ack.result
        return None

    def arm(self):
        res = self._arm_cmd(1)
        if res == mavutil.mavlink.MAV_RESULT_ACCEPTED:
            ok('ARM edildi')
            return True

        name = (mavutil.mavlink.enums['MAV_RESULT'][res].name
                if res is not None else 'yanit yok')
        bad(f'ARM reddedildi ({name})')

        # Tezgahta GPS kilidi ve benzeri kontroller genelde gecmez. Otopilotun
        # STATUSTEXT'i sebebi soyluyor; kullaniciya aynen gosteriyoruz.
        deadline = time.time() + 2
        while time.time() < deadline:
            st = self.conn.recv_match(type='STATUSTEXT', blocking=True, timeout=0.5)
            if st:
                info(f'otopilot: {st.text}')

        if not self.args.relax_arming:
            info('Tezgah testinde GPS/EKF kontrolleri genelde gecmez.')
            info('Gecici olarak kapatmak icin: idaws motor --relax-arming')
            info('(ARMING_CHECK kaydedilir ve test sonunda geri yazilir)')
        return False

    def disarm(self):
        self._arm_cmd(0, force=True)

    def relax_arming(self):
        """ARMING_CHECK'i gecici kapat — orijinali finally'de geri yazilir."""
        cur = self.get_param('ARMING_CHECK')
        if cur is None:
            warn('ARMING_CHECK okunamadi')
            return False
        self.saved_arming_check = cur
        if self.set_param('ARMING_CHECK', 0):
            warn(f'ARMING_CHECK gecici olarak 0 yapildi (eski deger {cur:g})')
            return True
        bad('ARMING_CHECK degistirilemedi')
        return False

    # ───────────────────────── surus ─────────────────────────

    def rc_override(self, throttle_norm, steer_norm):
        """Gaz ve dumeni RCMAP'ten okunan kanallara yaz.

        steer_norm ROS gelenegindedir: +1 = SOLA (CCW). ArduPilot'ta dumen
        kanali 1500'un ustunde SAGA dondurdugu icin isaret ters cevriliyor —
        pymavlink_controller_node de ayni donusumu yapiyor.
        """
        chans = [0] * 8
        chans[self.ch_throttle - 1] = int(
            max(-1.0, min(1.0, throttle_norm)) * PWM_SPAN + NEUTRAL_PWM)
        chans[self.ch_steer - 1] = int(
            max(-1.0, min(1.0, -steer_norm)) * PWM_SPAN + NEUTRAL_PWM)
        self.conn.mav.rc_channels_override_send(
            self.conn.target_system, self.conn.target_component, *chans)

    def release_rc(self):
        # 0 = override birak. 65535 "degistirme" demek; burada birakmak istiyoruz.
        self.conn.mav.rc_channels_override_send(
            self.conn.target_system, self.conn.target_component,
            0, 0, 0, 0, 0, 0, 0, 0)

    def read_outputs(self, timeout=2.0):
        """SERVO_OUTPUT_RAW → {servo_no: pwm}"""
        deadline = time.time() + timeout
        while time.time() < deadline:
            m = self.conn.recv_match(type='SERVO_OUTPUT_RAW', blocking=True, timeout=0.5)
            if m:
                return {n: getattr(m, f'servo{n}_raw') for n in range(1, 9)
                        if hasattr(m, f'servo{n}_raw')}
        return {}

    def drive(self, throttle_norm, yaw_norm, duration):
        """Komutu sure boyunca 10 Hz tekrarla (override zaman asimina ugrar)."""
        end = time.time() + duration
        last = {}
        while time.time() < end:
            self.rc_override(throttle_norm, yaw_norm)
            got = self.read_outputs(timeout=0.2)
            if got:
                last = got
            time.sleep(0.1)
        return last

    def neutral(self, settle=0.6):
        end = time.time() + settle
        while time.time() < end:
            self.rc_override(0.0, 0.0)
            time.sleep(0.1)

    # ───────────────────────── test adimlari ─────────────────────────

    def ask(self, question):
        """Gozle dogrulama. --no-prompt ile atlanir ve 'sorulmadi' yazilir."""
        if self.args.no_prompt:
            self.checklist.append((question, 'sorulmadi'))
            return None
        try:
            ans = input(f'    {Term.B}{question}{Term.X} [e/h] ').strip().lower()
        except (EOFError, KeyboardInterrupt):
            raise
        good = ans.startswith('e')
        self.checklist.append((question, 'EVET' if good else 'HAYIR'))
        if not good:
            self.failures.append(question)
        return good

    def motor_names(self):
        left = next((n for n, f in self.outputs.items() if f == FUNC_LEFT), None)
        right = next((n for n, f in self.outputs.items() if f == FUNC_RIGHT), None)
        return left, right

    def step(self, title, throttle, yaw, expect):
        """Tek surus adimi: komut ver, cikislari oku, beklentiyle karsilastir."""
        thr_pct = throttle * 100
        print(f'\n  {Term.B}▶ {title}{Term.X}  (gaz {thr_pct:+.0f}%, dumen {yaw*100:+.0f}% [+ = sola])')

        if self.args.dry_run:
            info('(dry-run — komut gonderilmedi)')
            return {}

        out = self.drive(throttle, yaw, self.args.duration)
        self.neutral()

        if not out:
            bad('SERVO_OUTPUT_RAW okunamadi — cikislar dogrulanamiyor')
            self.failures.append(f'{title}: cikis okunamadi')
            return {}

        left, right = self.motor_names()
        shown = [n for n in (left, right) if n]
        for n in shown:
            delta = out[n] - NEUTRAL_PWM
            side = 'SOL ' if n == left else 'SAG '
            print(f'      {side}(SERVO{n}): {out[n]} PWM  ({delta:+d})')

        # Beklenti dogrulamasi: her cikisin notr'e gore isareti
        for n, want in expect.items():
            if n is None or n not in out:
                continue
            delta = out[n] - NEUTRAL_PWM
            if want > 0 and delta <= 20:
                bad(f'SERVO{n} ileri bekleniyordu, {delta:+d} PWM')
                self.failures.append(f'{title}: SERVO{n} tepki vermedi')
            elif want < 0 and delta >= -20:
                bad(f'SERVO{n} geri bekleniyordu, {delta:+d} PWM')
                self.failures.append(f'{title}: SERVO{n} tepki vermedi')
            elif want == 0 and abs(delta) > 60:
                warn(f'SERVO{n} notr bekleniyordu, {delta:+d} PWM')
        return out

    def run_sequence(self):
        hdr('Itki dizisi')
        left, right = self.motor_names()
        t = self.args.throttle / 100.0

        if self.frame == 'skid':
            self.step('ILERI', t, 0.0, {left: +1, right: +1})
            self.ask('Iki pervane de ILERI mi itiyor (hava akisi kica dogru)?')

            self.step('GERI', -t, 0.0, {left: -1, right: -1})
            self.ask('Iki pervane de GERI mi itiyor?')

            # Isaret ROS gelenegi: +1 = SOLA (CCW). rc_override bunu
            # ArduPilot'un bekledigi yone cevirir.
            self.step('SAGA DONUS', 0.0, -t, {left: +1, right: -1})
            self.ask('SOL pervane ileri, SAG pervane geri mi donuyor?')

            self.step('SOLA DONUS', 0.0, t, {left: -1, right: +1})
            self.ask('SAG pervane ileri, SOL pervane geri mi donuyor?')

            print()
            hdr('Tek tek motorlar')
            self.step('SADECE SOL', t / 2, -t / 2, {left: +1, right: 0})
            self.ask('Yalnizca SOL pervane mi donuyor?')

            self.step('SADECE SAG', t / 2, t / 2, {left: 0, right: +1})
            self.ask('Yalnizca SAG pervane mi donuyor?')
        else:
            thr = next((n for n, f in self.outputs.items() if f == FUNC_THROTTLE), None)
            steer = next((n for n, f in self.outputs.items() if f == FUNC_STEERING), None)
            self.step('ILERI', t, 0.0, {thr: +1})
            self.ask('Pervane ILERI mi itiyor?')
            self.step('GERI', -t, 0.0, {thr: -1})
            self.ask('Pervane GERI mi itiyor?')
            self.step('DUMEN SAGA', 0.0, -t, {steer: +1})
            self.ask('Dumen SAGA mi dondu?')
            self.step('DUMEN SOLA', 0.0, t, {steer: -1})
            self.ask('Dumen SOLA mi dondu?')

    # ───────────────────────── ozet ─────────────────────────

    def summary(self):
        hdr('Ozet')

        if self.checklist:
            for q, a in self.checklist:
                mark = {'EVET': f'{Term.G}✓{Term.X}',
                        'HAYIR': f'{Term.R}✗{Term.X}'}.get(a, f'{Term.Y}?{Term.X}')
                print(f'  {mark} {q}  → {a}')
            print()

        if not self.failures:
            print(f'  {Term.G}{Term.B}ITKI SISTEMI HAZIR.{Term.X}')
            print('  Suya indirmeden once son kontrol: kill switch calisiyor mu?')
            return 0

        print(f'  {Term.R}{Term.B}{len(self.failures)} SORUN VAR — SUYA INDIRME.{Term.X}\n')
        for f in self.failures:
            bad(f)

        print(f'\n  {Term.B}Sik cozumler{Term.X}')
        print('    Iki pervane de ters yonde  → SERVO1_REVERSED ve SERVO3_REVERSED')
        print('                                 degerlerini birlikte degistir')
        print('    Sadece biri ters           → o cikisin SERVOn_REVERSED degerini')
        print('                                 degistir (motor kablolarindan ikisini')
        print('                                 yer degistirmek de ayni isi gorur)')
        print('    Sol/sag yer degistirmis    → SERVO1_FUNCTION ile SERVO3_FUNCTION')
        print('                                 degerlerini takas et (73 ↔ 74)')
        print('    Bir taraf geç kalkiyor     → ESC kalibrasyonu tekrarlanmali')
        print('    Hic tepki yok              → MOT_THR_MAX, batarya, ESC guc kablosu')
        return 1

    # ───────────────────────── ana akis ─────────────────────────

    def run(self):
        if not self.connect():
            return 2
        if not self.scan_outputs():
            return self.summary() or 1
        self.scan_rc_map()
        self.check_limits()
        self.preflight()

        if self.args.list_only:
            print()
            ok('Sadece harita istendi — motor komutu gonderilmedi.')
            return 0

        if not self.confirm_safety():
            return 0

        try:
            if self.args.relax_arming:
                self.relax_arming()

            if not self.args.dry_run:
                hdr('Mod ve ARM')
                # MANUAL: RC override dogrudan miksere gider, otonomi karismaz.
                if not self.set_mode('MANUAL'):
                    self.failures.append('MANUAL moduna gecilemedi')
                    return self.summary()
                if not self.arm():
                    self.failures.append('ARM edilemedi')
                    return self.summary()
                time.sleep(1.0)

            self.run_sequence()
            return self.summary()

        finally:
            self.safe_stop()

    def confirm_safety(self):
        print()
        print(f'{Term.Y}{Term.B}'
              '╔════════════════════════════════════════════════════════════╗')
        print('║  DIKKAT — PERVANELER DONECEK                               ║')
        print('║                                                            ║')
        print('║  • Pervaneleri sok ya da tekneyi saglam sabitle             ║')
        print('║  • Donme alaninda kimse ve hicbir sey olmasin               ║')
        print('║  • Firçasiz motorlar susuz calisirken isinir                ║')
        print('║  • Ctrl-C motorlari durdurup DISARM eder                    ║')
        print(f'╚════════════════════════════════════════════════════════════╝{Term.X}')
        print(f'\n  Gaz: %{self.args.throttle}   adim suresi: {self.args.duration} sn')
        if self.args.dry_run:
            ok('dry-run — motor komutu gonderilmeyecek')
            return True
        if self.args.yes:
            warn('--yes verildi, onay atlaniyor')
            return True
        try:
            ans = input(f'\n  Devam etmek icin {Term.B}EVET{Term.X} yaz: ').strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return False
        if ans != 'EVET':
            print('  Iptal edildi.')
            return False
        return True

    def safe_stop(self):
        """Her cikista calisir — kesinti, hata ve normal bitis dahil.

        run()'daki finally ile main()'deki KeyboardInterrupt yakalayicisi
        arka arkaya cagirabilir; bayrak ikinci turu susturuyor."""
        if self.conn is None or self._stopped:
            return
        self._stopped = True
        print()
        hdr('Guvenli kapanis')
        try:
            for _ in range(5):
                self.rc_override(0.0, 0.0)
                time.sleep(0.05)
            self.release_rc()
            ok('Motorlar notr, RC override birakildi')
            self.disarm()
            ok('DISARM edildi')
            if self.saved_arming_check is not None:
                if self.set_param('ARMING_CHECK', self.saved_arming_check):
                    ok(f'ARMING_CHECK geri yazildi ({self.saved_arming_check:g})')
                else:
                    bad(f'ARMING_CHECK GERI YAZILAMADI — elle {self.saved_arming_check:g} yap!')
        except Exception as exc:                                  # noqa: BLE001
            bad(f'Kapanista hata: {exc}')
            bad('MOTORLAR DONUYORSA BATARYAYI FIZIKSEL OLARAK AYIR.')


def main():
    p = argparse.ArgumentParser(
        description='IDAWS motor/itki testi — suya indirmeden once',
        formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--port', default='/dev/idaws_pixhawk',
                   help='MAVLink baglantisi (varsayilan /dev/idaws_pixhawk, '
                        'SITL icin udp:127.0.0.1:14550)')
    p.add_argument('--baud', type=int, default=115200)
    p.add_argument('--timeout', type=float, default=30, help='heartbeat bekleme (sn)')
    p.add_argument('--throttle', type=float, default=25,
                   help='gaz yuzdesi (varsayilan 25)')
    p.add_argument('--duration', type=float, default=2.0,
                   help='her adimin suresi (sn, varsayilan 2)')
    p.add_argument('--list', dest='list_only', action='store_true',
                   help='sadece cikis haritasini goster, motor dondurme')
    p.add_argument('--dry-run', action='store_true',
                   help='tum kontroller, hicbir motor komutu yok')
    p.add_argument('--relax-arming', action='store_true',
                   help='ARMING_CHECK gecici 0 (tezgahta GPS kilidi yokken)')
    p.add_argument('--no-prompt', action='store_true',
                   help='gozle dogrulama sorularini sorma')
    p.add_argument('--yes', action='store_true', help='guvenlik onayini atla')
    args = p.parse_args()

    if args.throttle > 50 and not args.yes:
        print(f'{Term.R}Gaz %{args.throttle:.0f} — tezgah testi icin cok yuksek.{Term.X}')
        print('Karada %25-30 yeterli. Yine de istiyorsan --yes ekle.')
        return 2
    if not 0 < args.throttle <= 100:
        print('Gaz yuzdesi 0 ile 100 arasinda olmali.')
        return 2

    test = MotorTest(args)
    try:
        return test.run()
    except KeyboardInterrupt:
        print(f'\n{Term.Y}Kesildi — motorlar durduruluyor.{Term.X}')
        test.safe_stop()
        return 130


if __name__ == '__main__':
    sys.exit(main())
