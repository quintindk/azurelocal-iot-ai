#!/usr/bin/env bash
# Read-only Azure hand-off for a Bicep consumer accepting spoke and privateDnsZoneIds.
set -euo pipefail

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
usage() {
  echo 'Usage: export-spoke-params.sh --spoke-sub ID --spoke-rg NAME [--spoke-vnet NAME] --dns-sub ID --dns-rg NAME --consumer FILE [--out FILE]'
  echo 'Output defaults to the user state directory. The consumer path is resolved from the current directory.'
}
spoke_sub='' spoke_rg='' spoke_vnet='' dns_sub='' dns_rg='' consumer='' out=''
while (($#)); do
  case "$1" in
    -h|--help) usage; exit 0;;
    --spoke-sub|--spoke-rg|--spoke-vnet|--dns-sub|--dns-rg|--consumer|--out)
      [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "missing value for $1"
      key=${1#--}; printf -v "${key//-/_}" '%s' "$2"; shift 2;;
    *) die "unknown option: $1";;
  esac
done
[[ -n "$spoke_sub" && -n "$spoke_rg" && -n "$dns_sub" && -n "$dns_rg" && -f "$consumer" ]] || { usage >&2; exit 2; }
command -v az >/dev/null || die 'Azure CLI is required'
command -v python3 >/dev/null || die 'Python 3 is required'
state=${XDG_STATE_HOME:-$HOME/.local/state}/azurelocal-iot-ai
out=${out:-$state/${spoke_rg}-handoff.bicepparam}
out=$(realpath -m -- "$out")
repo=$(realpath -- "$(dirname -- "$0")/..")
[[ "$out" != "$repo" && "$out" != "$repo/"* ]] || die 'live hand-offs must be written outside the repository'
umask 077
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
if [[ -z "$spoke_vnet" ]]; then
  names=$(az network vnet list --subscription "$spoke_sub" -g "$spoke_rg" --query '[].name' -o tsv)
  [[ -n "$names" && "$names" != *$'\n'* ]] || die 'expected one VNet, otherwise pass --spoke-vnet'
  spoke_vnet=$names
fi
az network vnet show --subscription "$spoke_sub" -g "$spoke_rg" -n "$spoke_vnet" -o json > "$scratch/vnet.json"
az network vnet subnet list --subscription "$spoke_sub" -g "$spoke_rg" --vnet-name "$spoke_vnet" -o json > "$scratch/subnets.json"
az network private-dns zone list --subscription "$dns_sub" -g "$dns_rg" -o json > "$scratch/zones.json"
python3 - "$scratch" "$out" "$consumer" "$spoke_sub" "$spoke_rg" <<'PY'
import json, os, re, sys, tempfile
from pathlib import Path

scratch, out, consumer = map(Path, sys.argv[1:4])
subscription, group = sys.argv[4:]

def read(name):
    return json.loads((scratch / (name + '.json')).read_text())

def key(name):
    return name if re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]*', name) else bicep(name)

def bicep(value):
    if isinstance(value, str):
        return "'" + value.replace('\\', '\\\\').replace("'", "\\'").replace('${', '\\${').replace('\n', '\\n').replace('\r', '\\r') + "'"
    if isinstance(value, dict):
        return '{\n' + ''.join(f'  {key(k)}: {bicep(v)}\n' for k, v in sorted(value.items())) + '}'
    return '[\n' + ''.join('  ' + bicep(v) + '\n' for v in value) + ']'

vnet = read('vnet')
subnets = {s['name']: {'name': s['name'], 'resourceId': s['id'], 'addressPrefixes': s.get('addressPrefixes') or [s['addressPrefix']]} for s in read('subnets')}
zones = {z['name']: z['id'] for z in read('zones')}
if not subnets or not zones:
    raise SystemExit('Expected existing spoke subnets and central DNS zones')
for name, alias in {
    'privatelink.vaultcore.azure.net': 'keyVault', 'privatelink.blob.core.windows.net': 'blob',
    'privatelink.azurecr.io': 'acr', 'privatelink.azure-devices.net': 'iotHub',
    'privatelink.servicebus.windows.net': 'serviceBus',
}.items():
    if name in zones:
        zones[alias] = zones[name]
spoke = dict(subscriptionId=subscription, resourceGroupName=group, location=vnet['location'],
             vnetName=vnet['name'], vnetResourceId=vnet['id'], addressPrefixes=vnet['addressSpace']['addressPrefixes'], subnets=subnets)
relative = os.path.relpath(consumer.resolve(), out.parent)
if not relative.startswith('../'):
    relative = './' + relative
out.parent.mkdir(parents=True, exist_ok=True)
# `using none` would hide type errors. Point at the real consumer and let Bicep check it.
with tempfile.NamedTemporaryFile(mode='w', dir=out.parent, delete=False) as handle:
    tmp = Path(handle.name)
    try:
        handle.write(f'// Local hand-off. Populate any remaining required parameters before use.\nusing {bicep(relative)}\n\n'
                     f'param spoke = {bicep(spoke)}\n\nparam privateDnsZoneIds = {bicep(zones)}\n')
        handle.close()
        tmp.replace(out)
    finally:
        tmp.unlink(missing_ok=True)
PY
printf 'Wrote spoke hand-off to %s\n' "$out" >&2
