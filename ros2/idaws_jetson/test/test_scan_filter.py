"""
scan_filter_node hizalama testleri.

Neden var: yaw_offset + mirror birleşimi ilk yazılışta indis kaydırmalarını
sırayla uyguluyordu ve aynalama açı eksenini ters çevirdiği için dönme yanlış
yöne gidiyordu. Sonuç, aracın engelin yanlış tarafından dönmesiydi — kodu
okuyarak fark edilmesi zor, suda pahalı. Bu test o birleşimi sabitliyor.

Çalıştırma:
  python3 -m pytest ros2/idaws_jetson/test/test_scan_filter.py -v
"""

import math

import numpy as np
import pytest

from idaws_jetson.scan_filter_node import ScanFilterNode


N = 360
INC = 2 * math.pi / N
AMIN = -math.pi


class _Fake:
    """ScanFilterNode._permutation yalnız _yaw ve _mirror kullanır; testte
    ROS bağlamı kurmamak için minimal bir taşıyıcı yeterli."""

    def __init__(self, yaw_deg=0.0, mirror=False):
        self._yaw = math.radians(yaw_deg)
        self._mirror = mirror

    def perm(self, n=N, angle_min=AMIN, inc=INC):
        return ScanFilterNode._permutation(self, n, angle_min, inc)


def _scan_with_target(deg, n=N, angle_min=AMIN, inc=INC):
    """Verilen açıda tek yakın dönüş içeren sahte tarama."""
    ranges = np.full(n, 10.0)
    ranges[int(round((math.radians(deg) - angle_min) / inc)) % n] = 2.0
    return ranges


def _bearing_of_nearest(ranges, angle_min=AMIN, inc=INC):
    angle = angle_min + int(np.argmin(ranges)) * inc
    return math.degrees((angle + math.pi) % (2 * math.pi) - math.pi)


def _assert_bearing(got, want, tol=1.0):
    delta = abs((got - want + 180.0) % 360.0 - 180.0)
    assert delta <= tol, f'{got:+.1f}° geldi, {want:+.1f}° bekleniyordu'


@pytest.mark.parametrize('yaw', [0.0, 30.0, -45.0, 90.0, 180.0])
def test_yaw_pruvayi_sifira_getirir(yaw):
    """LiDAR yaw kadar dönük monteliyse, pruvadaki hedef çıkışta 0°'de olmalı."""
    raw = _scan_with_target(-yaw)
    out = raw[_Fake(yaw_deg=yaw).perm()]
    _assert_bearing(_bearing_of_nearest(out), 0.0)


@pytest.mark.parametrize('yaw', [0.0, 25.0, -110.0])
def test_yaw_genel_aci(yaw):
    """Herhangi bir hedef, yaw'dan bağımsız olarak aynı araç açısına düşmeli."""
    raw = _scan_with_target(70.0 - yaw)
    out = raw[_Fake(yaw_deg=yaw).perm()]
    _assert_bearing(_bearing_of_nearest(out), 70.0)


@pytest.mark.parametrize('target', [0.0, 45.0, -90.0, 135.0, 180.0])
def test_aynalama_aci_yonunu_ters_cevirir(target):
    raw = _scan_with_target(target)
    out = raw[_Fake(mirror=True).perm()]
    _assert_bearing(_bearing_of_nearest(out), -target)


@pytest.mark.parametrize('target,yaw', [(30.0, 20.0), (-60.0, -35.0), (120.0, 90.0)])
def test_aynalama_ve_yaw_birlikte(target, yaw):
    """Sözleşme: önce aynala, sonra döndür → a_çıkış = −a_giriş + yaw.

    Kaydırmalar sırayla uygulanırsa buradaki sonuç yaw'ın iki katı kadar
    şaşar; regresyonu yakalayan asıl test budur.
    """
    raw = _scan_with_target(target)
    out = raw[_Fake(yaw_deg=yaw, mirror=True).perm()]
    _assert_bearing(_bearing_of_nearest(out), -target + yaw)


@pytest.mark.parametrize('yaw,mirror', [(0.0, False), (37.0, False),
                                        (0.0, True), (-123.0, True)])
@pytest.mark.parametrize('n', [359, 360, 1147, 1440])
def test_permutasyon_bijektif(yaw, mirror, n):
    """Hiçbir ışın kaybolmamalı veya çoğalmamalı — tek sayıda ışın dahil."""
    inc = 2 * math.pi / n
    perm = _Fake(yaw_deg=yaw, mirror=mirror).perm(n=n, angle_min=-math.pi, inc=inc)
    assert len(np.unique(perm)) == n
    assert perm.min() >= 0 and perm.max() < n
