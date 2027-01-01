import json
import os
import subprocess


def select_simulator(env):
    requested = env.get('PI_SIM_UDID')
    output = subprocess.check_output(
        ['arch', '-arm64', 'xcrun', 'simctl', 'list', 'devices', 'available', '-j'],
        env={**env, 'DEVELOPER_DIR': env.get('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')},
    )
    devices = [device for runtime, group in json.loads(output)['devices'].items()
               if '.iOS-' in runtime for device in group
               if device.get('isAvailable')
               and device.get('deviceTypeIdentifier') == 'com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro'
               and (not requested or device['udid'] == requested)]
    if not devices:
        raise SystemExit('An existing available iPhone 16 Pro simulator is required. Check PI_SIM_UDID.')
    return min(devices, key=lambda device: device['state'] != 'Booted')['udid']


if __name__ == '__main__':
    print(select_simulator(os.environ))
