#!/usr/bin/env python3
"""Inspect the HCI platform or an existing encrypted AKS Arc SMB mount."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

DRIVER = 'smb.csi.akshci.com'


def run_json(command, timeout):
    return json.loads(subprocess.check_output(command, text=True, encoding='utf-8-sig', timeout=timeout))


def host_health(args):
    path = Path(__file__).with_name('platform-health.ps1')
    # No passwords in arguments, environment variables or serialised requests.
    command = [args.powershell, '-NoProfile', '-File', str(path), '-Action', args.action,
               '-ClusterName', args.cluster, '-MocLocation', args.moc_location,
               '-Peer', args.peer, '-NodeList', ','.join(args.node)]
    if args.action == 'RepairMoc':
        if not args.target or not args.intent_id:
            raise ValueError('RepairMoc requires --target and --intent-id')
        command += ['-Target', args.target, '-IntentId', args.intent_id]
    if args.smb_guest or args.smb_share:
        if not args.smb_guest or not args.smb_share:
            raise ValueError('Supply both --smb-guest and --smb-share')
        command += ['-SmbGuest', args.smb_guest, '-SmbShare', args.smb_share]
    # Preserve the interactive credential prompt and the child exit status. Do
    # not impose a client-side timeout on a running repair with pending intent.
    return subprocess.run(command, check=False).returncode


def read_smb_mount(mounts, path):
    matches = []
    for line in mounts.splitlines():
        fields = line.split()
        if len(fields) < 4:
            continue
        _, mount, fstype, options = fields[:4]
        mount = re.sub(r'\\([0-7]{3})', lambda match: chr(int(match[1], 8)), mount)
        if mount == path:
            matches.append((fstype, set(options.split(','))))
    return len(matches) == 1 and matches[0][0] in {'cifs', 'smb3'} and {'vers=3.1.1', 'seal'} <= matches[0][1]


def csi_health(args):
    client = [args.kubectl, '--context', args.context, '--request-timeout=30s']
    namespace = ['--namespace', args.namespace]
    driver = run_json(client + ['get', 'csidriver', DRIVER, '-o', 'json'], args.timeout)
    pod = run_json(client + namespace + ['get', 'pod', args.pod, '-o', 'json'], args.timeout)
    if driver['metadata']['name'] != DRIVER or pod['status'].get('phase') != 'Running':
        raise ValueError('Expected the native SMB CSI driver and running probe pod')
    container, = [c for c in pod['spec']['containers'] if c['name'] == args.container]
    mount, = [m for m in container.get('volumeMounts', []) if m['mountPath'] == args.mount_path]
    volume, = [v for v in pod['spec']['volumes'] if v['name'] == mount['name']]
    claim_name = volume['persistentVolumeClaim']['claimName']
    claim = run_json(client + namespace + ['get', 'pvc', claim_name, '-o', 'json'], args.timeout)
    if claim['status'].get('phase') != 'Bound':
        raise ValueError('Expected a bound persistent volume claim')
    pv = run_json(client + ['get', 'pv', claim['spec']['volumeName'], '-o', 'json'], args.timeout)
    spec = pv['spec']
    if spec.get('csi', {}).get('driver') != DRIVER or spec.get('claimRef', {}).get('uid') != claim['metadata']['uid']:
        raise ValueError('Persistent volume does not match the expected SMB CSI claim binding')
    mountinfo = subprocess.check_output(client + namespace + ['exec', args.pod, '-c', args.container, '--', 'cat', '/proc/mounts'],
                                       text=True, encoding='utf-8', timeout=args.timeout)
    # A changed pod name binding invalidates the readback. This is not a data-write probe.
    current = run_json(client + namespace + ['get', 'pod', args.pod, '-o', 'json'], args.timeout)
    if current['metadata']['uid'] != pod['metadata']['uid']:
        raise ValueError('The probe pod was replaced during inspection')
    healthy = read_smb_mount(mountinfo, args.mount_path)
    print(json.dumps({'driver': DRIVER, 'encryptedSmb311MountVerified': healthy}))
    return 0 if healthy else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    host = commands.add_parser('host', help='Run on the Windows Hyper-V outer host')
    host.add_argument('--powershell', default='powershell.exe')
    host.add_argument('--action', choices=('Inspect', 'RepairMoc'), default='Inspect')
    for name in ('cluster', 'moc-location', 'peer'):
        host.add_argument('--' + name, required=True)
    host.add_argument('--node', action='append', required=True, help='Repeat for every HCI node')
    for name in ('target', 'intent-id', 'smb-guest', 'smb-share'):
        host.add_argument('--' + name)
    csi = commands.add_parser('smb-csi', help='Read an existing Linux pod mount, without touching share data')
    for name in ('context', 'namespace', 'pod', 'container', 'mount-path'):
        csi.add_argument('--' + name, required=True)
    csi.add_argument('--kubectl', default='kubectl')
    csi.add_argument('--timeout', type=int, default=45)
    args = parser.parse_args()
    try:
        return host_health(args) if args.command == 'host' else csi_health(args)
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        print(f'Platform health check failed: {error}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
