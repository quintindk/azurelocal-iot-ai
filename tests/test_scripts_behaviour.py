"""Exercise real script entry points against local fakes. No cloud or SSH access."""

import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / 'scripts/localbox'
SPEC = importlib.util.spec_from_file_location('edge_platform_health', TOOLS / 'platform_health.py')
HEALTH = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(HEALTH)
PWSH = shutil.which('pwsh')

FAKE_AZ = r'''
import json, sys

args = sys.argv[1:]
verb = tuple(args[:3])
scope = args[args.index('--subscription') + 1]
if verb == ('network', 'vnet', 'list'):
    assert scope == 'spoke-example'
    print('vnet-example')
    sys.exit(0)
if verb == ('network', 'vnet', 'show'):
    assert scope == 'spoke-example' and args[args.index('-n') + 1] == 'vnet-example'
    result = {'name': 'vnet-example', 'id': '/example/vnet', 'location': 'southafricanorth',
              'addressSpace': {'addressPrefixes': ['10.200.16.0/22']}}
elif args[:4] == ['network', 'vnet', 'subnet', 'list']:
    assert scope == 'spoke-example' and args[args.index('--vnet-name') + 1] == 'vnet-example'
    result = [{'name': 'snet-private-endpoints', 'id': '/example/pe', 'addressPrefixes': ['10.200.17.0/26']},
              {'name': 'snet-localbox-host', 'id': '/example/host', 'addressPrefix': '10.200.16.0/24'}]
elif args[:4] == ['network', 'private-dns', 'zone', 'list']:
    assert scope == 'dns-example'
    result = [{'name': 'privatelink.vaultcore.azure.net', 'id': '/example/vault-zone'},
              {'name': 'privatelink.blob.core.windows.net', 'id': '/example/blob-zone'}]
else:
    raise AssertionError(f'Unexpected Azure CLI call: {args}')
print(json.dumps(result))
'''

PS_HARNESS = r'''
param([switch]$ContentionProbe, [switch]$PoolProbe)
$ErrorActionPreference = 'Stop'
$env:ProgramData = $PSScriptRoot
$global:mockLedger = Join-Path (Join-Path $PSScriptRoot 'GovernedLocalBox') 'Operations'
$null = New-Item -ItemType Directory -Path $global:mockLedger -Force
$global:mockMembers = @('NODE-A')
$global:mockWrites = 0
$global:mockFail = $true
$global:mockPools = @('S2D on edge-test')
$global:mockVms = @{ 'NODE-A' = [guid]::NewGuid(); 'NODE-B' = [guid]::NewGuid(); 'FILES-A' = [guid]::NewGuid() }
function Get-VM($Name) { [pscustomobject]@{ Id=$global:mockVms[$Name]; Name=$Name; State='Running' } }
function New-PSSession($VMId, $Credential) { $VMId }
function Remove-PSSession($Session) {}
function Get-SmbShare($Name) { @{ Name=$Name; Path=$PSScriptRoot; EncryptData=$true } }
function Get-SmbServerConfiguration { @{ EnableSMB1Protocol=$false; RejectUnencryptedAccess=$true } }
function Get-SmbSession { [pscustomobject]@{ Dialect='3.1.1' } }
function Get-Cluster { [pscustomobject]@{ Name='edge-test' } }
function Get-ClusterNode { 'NODE-A','NODE-B' | ForEach-Object { [pscustomobject]@{ Name=$_; State='Up' } } }
function Get-StoragePool([bool]$IsPrimordial) {
    if (!$PSBoundParameters.ContainsKey('IsPrimordial') -or $IsPrimordial) { throw 'Expected non-primordial pools only' }
    $global:mockPools | ForEach-Object { [pscustomobject]@{ FriendlyName=$_; HealthStatus='Healthy'; Size=10; AllocatedSize=4 } }
}
function Import-Module($Name) { if ($Name -ne 'Moc') { throw 'Unexpected module' } }
function Get-MocNode($Location, $TimeoutSeconds) {
    $global:mockMembers | ForEach-Object { [pscustomobject]@{ name=$_; location=$Location } }
}
function Get-PhysicalDisk { process { [pscustomobject]@{ HealthStatus='Healthy'; OperationalStatus='OK' } } }
function Get-ClusterSharedVolume {
    [pscustomobject]@{ Name='CSV'; State='Online'; OwnerNode=@{ Name='NODE-A' }; SharedVolumeInfo=@() }
}
function Get-StorageJob {}

function Invoke-Command {
    [CmdletBinding()]
    param($Session, $ArgumentList, $ScriptBlock)
    $code = $ScriptBlock.ToString()
    if ($code -match 'Get-StoragePool') {
        if ($Session -ne $global:mockVms['NODE-A']) { throw 'Cluster inspection must use peer' }
        $priorComputerName = $env:COMPUTERNAME
        try {
            $env:COMPUTERNAME = 'NODE-A'
            & $ScriptBlock @ArgumentList
        } finally { $env:COMPUTERNAME = $priorComputerName }
        return
    }
    if ($code -match 'Get-Service') {
        if ($Session -ne $global:mockVms['NODE-B']) { throw 'Agent inspection must use target' }
        return
    }
    if ($code -match 'Get-SmbShare') {
        if ($Session -ne $global:mockVms['FILES-A']) { throw 'Wrong SMB guest' }
        $priorComputerName = $env:COMPUTERNAME
        try {
            $env:COMPUTERNAME = 'FILES-A'
            & $ScriptBlock @ArgumentList
        } finally { $env:COMPUTERNAME = $priorComputerName }
        return
    }
    if ($code -match 'New-MocPhysicalNode') {
        if ($Session -ne $global:mockVms['NODE-A'] -or $ArgumentList[0] -ne 'NODE-B') { throw 'Expected peer-driven command for target' }
        $record = Get-ChildItem -LiteralPath $global:mockLedger -Filter '*.json'
        if (@($record).Count -ne 1) { throw 'Expected one durable intent before mutation' }
        $intent = Get-Content -Raw -LiteralPath $record.FullName | ConvertFrom-Json
        if ($intent.status -ne 'pending' -or $intent.id -ne 'change-test') { throw 'Unexpected intent' }
        $global:mockWrites++
        if ($global:mockFail) { throw 'Simulated uncertain peer response' }
        $global:mockMembers += 'NODE-B'
        return
    }
    throw 'Unrecognised mocked remote operation'
}

function Expect-Error($Command, $Pattern) {
    try { & $Command } catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected error: $Pattern"
}

$credential = [PSCredential]::new('test', (ConvertTo-SecureString 'synthetic' -AsPlainText -Force))
$common = @{ClusterName='edge-test'; MocLocation='test-location'; Peer='NODE-A'; NodeList='NODE-A,NODE-B'; NodeCredential=$credential}
$repair = @{Action='RepairMoc'; Target='NODE-B'; IntentId='change-test'}
$tool = $env:EDGE_TEST_HEALTH_SCRIPT
if ($PoolProbe) {
    foreach ($name in 'S2D on edge-test','SU1_Pool') {
        $global:mockPools = @($name, 'Unrelated_Pool')
        $result = & $tool @common | ConvertFrom-Json
        if ($result.cluster.pool.health -ne 'Healthy') { throw "Missing pool readback for $name" }
    }
    $poolError = 'Expected exactly one S2D or SU1 storage pool'
    $global:mockPools = @('Unrelated_Pool')
    Expect-Error { & $tool @common } $poolError
    $global:mockPools = @('S2D on edge-test', 'SU1_Pool')
    Expect-Error { & $tool @common } $poolError
    exit 0
}
if ($ContentionProbe) {
    Expect-Error { & $tool @common @repair } 'Another MOC repair is running*'
    if ($global:mockWrites -ne 0 -or @(Get-ChildItem $global:mockLedger).Count) { throw 'Contended repair changed state' }
    exit 0
}

# The production mutex is exercised across separate local processes.
$mutex = [Threading.Mutex]::new($false, 'Global\GovernedLocalBoxMocRepair')
if (!$mutex.WaitOne(0)) { throw 'MOC repair lock is already in use' }
$pwshBin = if ($env:EDGE_TEST_PWSH) { $env:EDGE_TEST_PWSH } else { (Get-Process -Id $PID).Path }
try {
    & $pwshBin -NoProfile -NonInteractive -File $PSCommandPath -ContentionProbe
    if ($LASTEXITCODE -ne 0) { throw 'Contended repair was not blocked' }
} finally { $mutex.ReleaseMutex(); $mutex.Dispose() }

$before = & $tool @common -SmbGuest FILES-A -SmbShare edge-data -SmbCredential $credential | ConvertFrom-Json
if ($before.missingMocMembers[0] -ne 'NODE-B' -or $global:mockWrites -ne 0) { throw 'Inspect was not read-only' }
if (!$before.smb.shareEncryptionEnabled -or !$before.smb.rejectsUnencrypted -or $before.smb.smb1Enabled -or
    $before.smb.sessionDialects[0] -ne '3.1.1' -or $before.smbCsiDriver -ne 'smb.csi.akshci.com') { throw 'Incorrect SMB readback' }

Expect-Error { & $tool @common @repair } 'Simulated uncertain peer response'
$record = Get-ChildItem -LiteralPath $global:mockLedger -Filter '*.json'
if ((Get-Content -Raw -LiteralPath $record.FullName | ConvertFrom-Json).status -ne 'pending') { throw 'Pending intent was lost' }
Expect-Error { & $tool @common @repair } 'Prior intent exists.*'
if ($global:mockWrites -ne 1) { throw 'Uncertain repair was replayed' }

# An independent observation can reconcile a prior attempt without repeating it.
$global:mockMembers += 'NODE-B'
$result = & $tool @common @repair | ConvertFrom-Json
if ($result.repairEffect -ne 'already-present' -or $global:mockWrites -ne 1 -or
    (Get-Content -Raw -LiteralPath $record.FullName | ConvertFrom-Json).status -ne 'observed-present') { throw 'Reconciliation not idempotent' }

# New target identity and independent fixture, to exercise successful first-time repair.
$global:mockVms['NODE-B'] = [guid]::NewGuid()
$global:mockMembers = @('NODE-A')
$global:mockFail = $false
$record | Remove-Item
$success = & $tool @common @repair | ConvertFrom-Json
$again = & $tool @common @repair | ConvertFrom-Json
if ($success.repairEffect -ne 'observed-present' -or $again.repairEffect -ne 'already-present' -or $global:mockWrites -ne 2) {
    throw 'Successful peer repair failed or was repeated'
}
'''


class ScriptsBehaviourTests(unittest.TestCase):
    def test_spoke_exporter_generates_only_the_read_only_handoff(self):
        with tempfile.TemporaryDirectory(prefix='edge-export-') as tmp:
            directory = Path(tmp)
            fake = directory / 'az'
            fake.write_text(f'#!{sys.executable}\n' + FAKE_AZ, encoding='utf-8')
            fake.chmod(0o700)
            out = directory / 'handoff.bicepparam'
            consumer = ROOT / 'infra/spoke/edge-localbox-platform-private-endpoints.bicep'
            command = ['bash', str(ROOT / 'scripts/export-spoke-params.sh'), '--spoke-sub', 'spoke-example',
                       '--spoke-rg', 'rg-edge-example', '--dns-sub', 'dns-example', '--dns-rg', 'rg-dns-example',
                       '--consumer', str(consumer), '--out', str(out)]
            env = {**os.environ, 'PATH': f'{directory}{os.pathsep}{os.environ["PATH"]}'}
            for _ in range(2):
                run = subprocess.run(command, cwd=ROOT, env=env, capture_output=True, text=True, timeout=20)
                self.assertEqual(run.returncode, 0, run.stderr)
                text = out.read_text(encoding='utf-8')
                if _ == 0:
                    original = text
                else:
                    self.assertEqual(original, text)
            self.assertEqual(stat.S_IMODE(out.stat().st_mode), 0o600)
            path, = re.findall(r"(?m)^using '([^']+)'$", text)
            self.assertEqual((out.parent / path).resolve(), consumer)
            self.assertEqual(re.findall(r'(?m)^param (\w+) =', text), ['spoke', 'privateDnsZoneIds'])
            for fragment in ("'snet-private-endpoints':", "'10.200.17.0/26'", "'snet-localbox-host':",
                             "'10.200.16.0/24'", "keyVault: '/example/vault-zone'", "blob: '/example/blob-zone'"):
                self.assertIn(fragment, text)

    def test_smb_mount_requires_exact_dialect_encryption_and_mount(self):
        baseline = '//files/edge /mnt/app\\040data cifs rw,vers=3.1.1,seal 0 0'
        self.assertTrue(HEALTH.read_smb_mount(baseline, '/mnt/app data'))
        for mount in (baseline.replace('3.1.1', '3.0'), baseline.replace(',seal', ''),
                      baseline.replace(',seal', ',sealing'), baseline.replace(' cifs ', ' nfs '),
                      baseline + '\n' + baseline):
            with self.subTest(mount=mount):
                self.assertFalse(HEALTH.read_smb_mount(mount, '/mnt/app data'))
        self.assertFalse(HEALTH.read_smb_mount(baseline, '/mnt/app'))

    def test_csi_mount_verifies_claim_binding_and_readback_with_mocked_kubectl(self):
        args = SimpleNamespace(kubectl='kubectl-fixture', context='edge-context', namespace='apps', pod='probe',
                               container='test', mount_path='/mnt/app', timeout=5)
        pod = {'metadata': {'uid': 'pod-identity'}, 'status': {'phase': 'Running'},
               'spec': {'containers': [{'name': 'test', 'volumeMounts': [{'name': 'files', 'mountPath': '/mnt/app'}]}],
                        'volumes': [{'name': 'files', 'persistentVolumeClaim': {'claimName': 'app-data'}}]}}
        synthetic = [json.dumps(item) for item in (
            {'metadata': {'name': HEALTH.DRIVER}}, pod,
            {'status': {'phase': 'Bound'}, 'spec': {'volumeName': 'data'}, 'metadata': {'uid': 'claim-identity'}},
            {'spec': {'csi': {'driver': HEALTH.DRIVER}, 'claimRef': {'uid': 'claim-identity'}}},
        )]
        mount = '//files/app /mnt/app cifs rw,vers=3.1.1,seal 0 0'
        with patch.object(HEALTH.subprocess, 'check_output', side_effect=[*synthetic, mount, json.dumps(pod)]) as stub:
            with contextlib.redirect_stdout(io.StringIO()) as captured:
                self.assertEqual(HEALTH.csi_health(args), 0)
            self.assertTrue(json.loads(captured.getvalue())['encryptedSmb311MountVerified'])
            exec_command = stub.call_args_list[4].args[0]
            self.assertEqual(exec_command[-7:], ['exec', 'probe', '-c', 'test', '--', 'cat', '/proc/mounts'])
            self.assertTrue(all(call.args[0][:3] == ['kubectl-fixture', '--context', 'edge-context']
                                for call in stub.call_args_list))
        with patch.object(HEALTH.subprocess, 'check_output', side_effect=[*synthetic, mount, '{"metadata":{"uid":"new"}}']):
            with self.assertRaisesRegex(ValueError, 'probe pod was replaced'):
                HEALTH.csi_health(args)

    def run_mocked_powershell_health(self, *args):
        with tempfile.TemporaryDirectory(prefix='edge-health-') as tmp:
            harness = Path(tmp) / 'mock-health.ps1'
            harness.write_text(PS_HARNESS, encoding='utf-8')
            run = subprocess.run([PWSH, '-NoProfile', '-NonInteractive', '-File', str(harness), *args],
                                 cwd=tmp, env={**os.environ, 'EDGE_TEST_HEALTH_SCRIPT': str(TOOLS / 'platform-health.ps1'),
                                               'EDGE_TEST_PWSH': PWSH},
                                 capture_output=True, text=True, timeout=40)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    @unittest.skipUnless(PWSH, 'pwsh is required to exercise the real PowerShell script with local fakes')
    def test_powershell_requires_exactly_one_recognised_storage_pool(self):
        self.run_mocked_powershell_health('-PoolProbe')

    @unittest.skipUnless(PWSH, 'pwsh is required to exercise the real PowerShell script with local fakes')
    def test_powershell_smb_and_moc_peer_repair_ledger(self):
        self.run_mocked_powershell_health()
