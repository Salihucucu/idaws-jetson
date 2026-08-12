from glob import glob

from setuptools import setup

package_name = 'idaws_jetson'

setup(
    name=package_name,
    version='1.0.0',
    packages=[package_name],
    data_files=[
        ('share/ament_index/resource_index/packages', ['resource/' + package_name]),
        ('share/' + package_name, ['package.xml']),
        ('share/' + package_name + '/launch', glob('launch/*.py')),
        ('share/' + package_name + '/config', glob('config/*.yaml')),
    ],
    install_requires=['setuptools'],
    zip_safe=True,
    maintainer='IDAWS Team',
    maintainer_email='team@idaws.dev',
    description='IDAWS gerçek araç dağıtımı: LiDAR entegrasyonu ve saha launch dosyaları',
    license='MIT',
    entry_points={
        'console_scripts': [
            'scan_filter_node = idaws_jetson.scan_filter_node:main',
        ],
    },
)
