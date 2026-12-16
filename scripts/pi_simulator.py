import json
import os
import subprocess


def select_simulator(env):
    if env.get('PI_SIM_UDID'):
        return env['PI_SIM_UDID']
    output = subprocess.check_output(
        ['arch', '-arm64', 'xcrun', 'simctl', 'list', 'devices', 'available', '-j'],
        env={**env, 'DEVELOPER_DIR': env.get('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')},
    )
    devices = [device for runtime, group in json.loads(output)['devices'].items()
               if '.iOS-' in runtime for device in group if device.get('isAvailable', True)]
    if not devices:
        raise SystemExit('No available iOS simulator. Install an iOS runtime or set PI_SIM_UDID.')
    return min(devices, key=lambda device: (device['state'] != 'Booted',
                                            'iPhone' not in device.get('deviceTypeIdentifier', '')))['udid']


if __name__ == '__main__':
    print(select_simulator(os.environ))
