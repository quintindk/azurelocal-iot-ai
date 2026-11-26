"""Compile the full worktree offline and inspect deployed ARM resource contracts."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
BICEP = os.environ.get('BICEP_BIN', str(Path.home() / '.azure/bin/bicep'))


def compile_file(path):
    kind = 'build-params' if path.suffix == '.bicepparam' else 'build'
    proc = subprocess.run([BICEP, kind, '--no-restore', '--stdout', str(path)],
                          text=True, capture_output=True, cwd=ROOT, timeout=120)
    if proc.returncode:
        raise RuntimeError(f'{path.relative_to(ROOT)} ({proc.returncode}):\n{proc.stderr}')
    result = json.loads(proc.stdout)
    if kind == 'build-params':
        result = json.loads(result['parametersJson'])
    # Stderr is diagnostic output, not a reason to discard valid ARM JSON.
    return path.relative_to(ROOT).as_posix(), result, proc.stderr


def resources(template):
    values = template.get('resources', [])
    return list(values.values()) if isinstance(values, dict) else values


def contexts(template, parent=None):
    yield template, parent
    for resource in resources(template):
        contents = resource.get('properties', {})
        if 'template' in contents:
            yield from contexts(contents['template'], contents)


def active_resources(template):
    for level, _ in contexts(template):
        yield from (r for r in resources(level) if not r.get('existing', False))


def find(template, type_name):
    return [r for r in active_resources(template) if r['type'].lower() == type_name.lower()]


def parameter(name):
    return f"[parameters('{name}')]"


def default_value(template, expression):
    match = re.fullmatch(r"\[parameters\('([^']+)'\)\]", str(expression))
    return template['parameters'][match.group(1)]['defaultValue'] if match else expression


class BicepContracts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        files = sorted(path for path in ROOT.rglob('*') if path.is_file() and '.git' not in path.relative_to(ROOT).parts
                       and (path.suffix == '.bicep' or path.name.endswith('.example.bicepparam')))
        if not files:
            raise AssertionError('No infrastructure files found')
        cls.compiled = {}
        issues = []
        with ThreadPoolExecutor(max_workers=min(4, len(files))) as executor:
            for path, future in zip(files, [executor.submit(compile_file, path) for path in files]):
                try:
                    name, arm, warnings = future.result()
                    cls.compiled[name] = arm
                    if warnings:
                        print(warnings, end='', flush=True)
                except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
                    issues.append(f'{path.relative_to(ROOT)}: {error}')
        if issues:
            raise AssertionError('Offline compilation failed:\n' + '\n'.join(issues))
        examples = sum(name.endswith('.bicepparam') for name in cls.compiled)
        print(f'Compiled {len(files) - examples} Bicep templates and {examples} example parameter files (offline, stdout only).', flush=True)

    def test_platform_bastion_is_private_premium(self):
        template = self.compiled['infra/platform/bastion.bicep']
        host, = find(template, 'Microsoft.Network/bastionHosts')
        self.assertEqual('Premium', host['sku']['name'])
        self.assertIs(host['properties']['enablePrivateOnlyBastion'], True)
        self.assertTrue(host['properties']['ipConfigurations'])
        for config in host['properties']['ipConfigurations']:
            self.assertNotIn('publicipaddress', {key.lower() for key in config['properties']})
            self.assertIn('AzureBastionSubnet', config['properties']['subnet']['id'])
        self.assertFalse(find(template, 'Microsoft.Network/publicIPAddresses'))

    def test_platform_scope_and_workspace_are_private(self):
        template = self.compiled['infra/platform/monitoring.bicep']
        (entry, module), = [(context, parent) for context, parent in contexts(template)
                           if any(r['type'].lower() == 'microsoft.insights/privatelinkscopes' and not r.get('existing') for r in resources(context))]
        scope, = [r for r in resources(entry) if r['type'].lower() == 'microsoft.insights/privatelinkscopes']
        self.assertEqual({'ingestionAccessMode': 'PrivateOnly', 'queryAccessMode': 'PrivateOnly'},
                         module['parameters']['accessModeSettings']['value'])
        self.assertIn(parameter('accessModeSettings')[1:-1], scope['properties']['accessModeSettings'])
        for context, parent in contexts(template):
            workspaces = [r for r in resources(context) if (r['type'].lower() == 'microsoft.operationalinsights/workspaces'
                          and not r.get('existing'))]
            if workspaces:
                break
        self.assertTrue(workspaces)
        for property_name in ('publicNetworkAccessForIngestion', 'publicNetworkAccessForQuery'):
            self.assertEqual(parent['parameters'][property_name]['value'], 'Disabled')
            self.assertEqual(workspaces[0]['properties'][property_name], parameter(property_name))

    def test_platform_vpn_allows_certificate_only_without_entra_settings(self):
        template = self.compiled['infra/platform/p2s.bicep']
        mode = template['parameters']['authenticationMode']
        self.assertEqual(mode['defaultValue'], 'Entra')
        self.assertEqual(set(mode['allowedValues']), {'Entra', 'Certificate', 'EntraAndCertificate'})
        variables = template['variables']
        self.assertEqual(variables['useEntra'], "[not(equals(parameters('authenticationMode'), 'Certificate'))]")
        self.assertEqual(variables['useCertificate'], "[not(equals(parameters('authenticationMode'), 'Entra'))]")
        server, = [r['properties']['parameters'] for r in resources(template)
                   if r['name'] == 'deploy-vpn-server-config']
        self.assertEqual(server['vpnProtocols']['value'], ['OpenVPN'])
        for key in ('aadTenant', 'aadIssuer', 'aadAudience'):
            self.assertTrue(server[key].endswith("createObject('value', null()))]"))
        for key in ('vpnClientRootCertificates', 'vpnClientRevokedCertificates'):
            self.assertIn(f"if(variables('useCertificate'), createObject('value', parameters('{key}'))", server[key])

    def test_secured_hub_firewall_readback_waits_for_firewall(self):
        template = self.compiled['infra/platform/modules/secured-hub.bicep']
        module = template['resources']['firewallReadback']
        self.assertEqual(module['condition'], parameter('deployFirewall'))
        self.assertIn('firewall', module['dependsOn'])
        name_input = module['properties']['parameters']['firewallName']['value']
        self.assertEqual(name_input, "[reference('firewall').outputs.name.value]")
        readback = module['properties']['template']
        self.assertFalse(resources(readback))
        lookup = readback['outputs']['privateIp']['value']
        self.assertIn("reference(resourceId('Microsoft.Network/azureFirewalls', parameters('firewallName')),", lookup)
        self.assertTrue(lookup.endswith('.hubIPAddresses.privateIPAddress]'))
        output = template['outputs']['firewallPrivateIp']['value']
        self.assertTrue(output.startswith("[if(parameters('deployFirewall'),"))
        self.assertIn("reference('firewallReadback').outputs.privateIp.value", output)

    def test_localbox_bootstrap_egress_owns_only_one_app_rule_group(self):
        template = self.compiled['infra/platform/network/localbox-bootstrap-egress.bicep']
        group, = active_resources(template)
        self.assertEqual(group['type'], 'Microsoft.Network/firewallPolicies/ruleCollectionGroups')
        self.assertIn(parameter('firewallPolicyName')[1:-1], group['name'])
        collection, = group['properties']['ruleCollections']
        self.assertEqual(collection['ruleCollectionType'], 'FirewallPolicyFilterRuleCollection')
        self.assertEqual(collection['action'], {'type': 'Allow'})
        self.assertEqual(collection['rules'], "[variables('rules')]")
        variables = template['variables']
        self.assertEqual(variables['source'], "[format('{0}/32', parameters('hostSourceIp'))]")
        for rule_name, protocol, port, input_name in (
            ('httpsRule', 'Https', 443, 'httpsFqdns'),
            ('httpCertificateRule', 'Http', 80, 'httpCertificateFqdns'),
        ):
            with self.subTest(rule=rule_name):
                rule = variables[rule_name]
                self.assertEqual(rule['ruleType'], 'ApplicationRule')
                self.assertEqual(rule['sourceAddresses'], ["[variables('source')]"])
                self.assertEqual(rule['targetFqdns'], parameter(input_name))
                self.assertEqual(rule['protocols'], [{'protocolType': protocol, 'port': port}])
                self.assertIs(rule['terminateTLS'], False)
                self.assertIs(rule['ipv6Rule'], False)
                self.assertFalse({'targetUrls', 'fqdnTags', 'webCategories', 'destinationAddresses', 'sourceIpGroups'} & rule.keys())
        self.assertIs(template['outputs']['trafficVerified']['value'], False)

    def test_spoke_subnets_and_forced_firewall_route(self):
        template = self.compiled['infra/spoke/edge-network.bicep']
        network, = [r['properties'] for r in resources(template)
                    if 'subnets' in r.get('properties', {}).get('parameters', {})]
        subnets = network['parameters']['subnets']['value']
        self.assertEqual({'snet-localbox-host', 'snet-private-endpoints'}, {s['name'] for s in subnets})
        for subnet in subnets:
            self.assertIs(subnet['defaultOutboundAccess'], False)
            self.assertEqual(subnet['privateEndpointNetworkPolicies'], 'Enabled')
            self.assertIs(subnet['associateRouteTable'], True)
            self.assertNotIn('routeTableResourceId', subnet)  # use the shared UDR, no override
        routes = network['parameters']['routes']['value']
        default, = [route['properties'] for route in routes if route['properties']['addressPrefix'] == '0.0.0.0/0']
        self.assertEqual(default['nextHopType'], 'VirtualAppliance')
        self.assertEqual(default['nextHopIpAddress'], parameter('firewallPrivateIp'))
        vnet, = [r['properties'] for r in resources(network['template'])
                 if 'subnets' in r.get('properties', {}).get('parameters', {})]
        transform, = vnet['parameters']['subnets']['copy']
        for prop in ('defaultOutboundAccess', 'privateEndpointNetworkPolicies', 'associateRouteTable'):
            self.assertIn(f"tryGet(parameters('subnets')[copyIndex('value')], '{prop}')", transform['input'])
        self.assertIn("reference('routeTable').outputs.resourceId.value", transform['input'])
        (subnet_module, subnet_arm), = [(parent, r) for level, parent in contexts(vnet['template'], vnet)
                                        for r in resources(level) if r['type'].lower() == 'microsoft.network/virtualnetworks/subnets']
        for prop in ('defaultOutboundAccess', 'privateEndpointNetworkPolicies', 'routeTableResourceId'):
            self.assertIn(f"[copyIndex()], '{prop}')", subnet_module['parameters'][prop]['value'])
        self.assertEqual(subnet_arm['properties']['defaultOutboundAccess'], parameter('defaultOutboundAccess'))
        self.assertEqual(subnet_arm['properties']['privateEndpointNetworkPolicies'], parameter('privateEndpointNetworkPolicies'))
        self.assertIn(parameter('routeTableResourceId')[1:-1], subnet_arm['properties']['routeTable'])
        (route_module, route_arm), = [(r['properties'], arm) for r in resources(network['template'])
                                      if r.get('properties', {}).get('parameters', {}).get('routes', {}).get('value') == parameter('routes')
                                      for arm in find(r['properties']['template'], 'Microsoft.Network/routeTables')]
        self.assertEqual(route_module['parameters']['routes']['value'], route_arm['properties']['routes'])

    def test_workload_layers_deploy_no_public_ip(self):
        for path, template in self.compiled.items():
            if path.startswith(('infra/spoke/', 'infra/localbox/', 'infra/edge-ai-iot/')) and path.endswith('.bicep'):
                with self.subTest(template=path):
                    self.assertFalse(find(template, 'Microsoft.Network/publicIPAddresses'))

    def test_localbox_is_brownfield_and_split_region(self):
        template = self.compiled['infra/localbox/main.governed-localbox.bicep']
        for kind in ('publicIPAddresses', 'bastionHosts', 'virtualNetworks', 'virtualNetworks/subnets', 'routeTables', 'networkSecurityGroups'):
            self.assertFalse(find(template, 'Microsoft.Network/' + kind))
        module, = [parent for level, parent in contexts(template) if parent and find(level, 'Microsoft.Compute/virtualMachines')]
        self.assertEqual(module['parameters']['location']['value'], parameter('computeLocation'))
        self.assertEqual(module['parameters']['azureLocalInstanceLocation']['value'], parameter('azureLocalInstanceLocation'))
        self.assertEqual(module['parameters']['azureLocalResourceGroup']['value'], parameter('azureLocalResourceGroup'))
        registration = module['template']['outputs']['registrationTarget']['value']
        self.assertEqual(registration['location'], parameter('azureLocalInstanceLocation'))
        self.assertEqual(registration['resourceGroup'], parameter('azureLocalResourceGroup'))
        host, = find(template, 'Microsoft.Compute/virtualMachines')
        self.assertEqual(host['location'], parameter('location'))
        self.assertGreaterEqual(host['apiVersion'], '2025-11-01')
        self.assertEqual(host['properties']['securityProfile']['securityType'], 'Standard')
        nic, = find(template, 'Microsoft.Network/networkInterfaces')
        self.assertIs(nic['properties']['enableAcceleratedNetworking'], True)
        self.assertIs(nic['properties']['enableIPForwarding'], False)
        cfg, = [config['properties'] for config in nic['properties']['ipConfigurations']]
        self.assertEqual(cfg['subnet']['id'], parameter('hostSubnetResourceId'))
        self.assertNotIn('publicipaddress', {key.lower() for key in cfg})
        profile = host['properties']['storageProfile']
        self.assertEqual(profile['osDisk']['managedDisk']['storageAccountType'], 'Premium_LRS')
        disks, = [copy['input'] for copy in profile['copy'] if copy['name'] == 'dataDisks']
        self.assertEqual(disks['managedDisk']['storageAccountType'], 'Premium_LRS')
        self.assertEqual(disks['diskSizeGB'], parameter('dataDiskSizeGiB'))
        self.assertEqual(module['parameters']['dataDiskSizeGiB']['value'], parameter('dataDiskSizeGiB'))
        self.assertEqual(template['parameters']['dataDiskSizeGiB']['allowedValues'], [256, 512])
        example = self.compiled['infra/localbox/main.governed-localbox.example.bicepparam']['parameters']
        self.assertNotEqual(example['computeLocation']['value'], example['azureLocalInstanceLocation']['value'])

    def test_localbox_private_prerequisites_have_no_witness_or_shared_key(self):
        template = self.compiled['infra/localbox/localbox-platform-prereqs.bicep']
        vault, = find(template, 'Microsoft.KeyVault/vaults')
        self.assertEqual(vault['properties']['publicNetworkAccess'], 'Disabled')
        self.assertEqual(vault['properties']['networkAcls'], {'defaultAction': 'Deny', 'bypass': 'None'})
        self.assertIs(vault['properties']['enableRbacAuthorization'], True)
        self.assertIs(vault['properties']['enablePurgeProtection'], True)
        self.assertIs(vault['properties']['enabledForTemplateDeployment'], False)
        self.assertNotIn('enableVaultTemplateDeployment', template['parameters'])
        diagnostic, = find(template, 'Microsoft.Storage/storageAccounts')
        self.assertEqual(diagnostic['properties']['publicNetworkAccess'], 'Disabled')
        self.assertIs(diagnostic['properties']['allowSharedKeyAccess'], False)
        audit, = find(template, 'Microsoft.Insights/diagnosticSettings')
        self.assertEqual(audit['properties']['logs'], [{'category': 'AuditEvent', 'enabled': True}])
        self.assertIn('storageAccountId', audit['properties'])
        self.assertEqual(set(template['outputs']), {'keyVaultId', 'diagnosticStorageId'})
        leaf = self.compiled['infra/localbox/modules/deployment-vault.bicep']
        self.assertEqual({resource['type'] for resource in active_resources(leaf)},
                         {'Microsoft.KeyVault/vaults', 'Microsoft.Insights/diagnosticSettings'})
        endpoint = self.compiled['infra/spoke/edge-localbox-platform-private-endpoints.bicep']
        self.assertIs(endpoint['parameters']['targetResourcesReady']['defaultValue'], False)
        profile, = [value for value in endpoint['variables'].values()
                    if isinstance(value, dict) and 'targets' in value]
        self.assertEqual({target['key'] for target in profile['targets']}, {'deploymentVault', 'diagnosticBlob'})

    def test_localbox_private_cluster_stages_are_separate(self):
        credentials = self.compiled['infra/localbox/localbox-cluster-credentials.bicep']
        self.assertEqual({r['type'] for r in active_resources(credentials)}, {'Microsoft.KeyVault/vaults/secrets'})
        secrets = find(credentials, 'Microsoft.KeyVault/vaults/secrets')
        self.assertEqual(len(secrets), 2)
        self.assertEqual({r['properties']['value'] for r in secrets},
                         {parameter('localCredential'), parameter('lcmCredential')})
        self.assertTrue(all(credentials['parameters'][key]['type'] == 'securestring'
                            for key in ('localCredential', 'lcmCredential')))
        self.assertFalse(credentials.get('outputs'))
        shell = self.compiled['infra/localbox/localbox-cluster-shell.bicep']
        self.assertEqual({r['type'] for r in active_resources(shell)},
                         {'Microsoft.AzureStackHCI/edgeDevices', 'Microsoft.AzureStackHCI/clusters'})
        cluster, = find(shell, 'Microsoft.AzureStackHCI/clusters')
        self.assertEqual(cluster['identity'], {'type': 'SystemAssigned'})
        self.assertEqual(shell['parameters']['arcNodeNames']['minLength'], 3)
        self.assertEqual(shell['parameters']['arcNodeNames']['maxLength'], 3)
        roles = self.compiled['infra/localbox/localbox-cluster-vault-role.bicep']
        role, = active_resources(roles)
        self.assertEqual(role['type'], 'Microsoft.Authorization/roleAssignments')
        self.assertIn("resourceId('Microsoft.KeyVault/vaults', parameters('vaultName'))", role['scope'])
        self.assertEqual(role['properties']['principalId'], parameter('clusterPrincipalId'))

    def test_localbox_service_settings_are_three_node_no_witness(self):
        template = self.compiled['infra/localbox/localbox-cluster-settings.bicep']
        settings, = active_resources(template)
        self.assertEqual(settings['type'], 'Microsoft.AzureStackHCI/clusters/deploymentSettings')
        self.assertEqual(template['parameters']['deploymentMode']['allowedValues'], ['Validate', 'Deploy'])
        self.assertNotIn('defaultValue', template['parameters']['deploymentMode'])
        self.assertEqual(template['parameters']['nodes']['minLength'], 3)
        self.assertEqual(template['parameters']['nodes']['maxLength'], 3)
        properties = settings['properties']
        self.assertEqual(properties['deploymentMode'], parameter('deploymentMode'))
        self.assertIn("resourceId('Microsoft.HybridCompute/machines',", properties['copy'][0]['input'])
        data = properties['deploymentConfiguration']['scaleUnits'][0]['deploymentData']
        for name in ('witnessType', 'witnessPath', 'cloudAccountName', 'azureServiceEndpoint'):
            self.assertEqual(data['cluster'][name], '')
        self.assertEqual(template['variables']['secretAliases'],
                         ['LocalAdminCredential', 'AzureStackLCMUserCredential'])
        secret_copy, = (entry for entry in data['copy'] if entry['name'] == 'secrets')
        alias = "variables('secretAliases')[copyIndex('secrets')]"
        self.assertEqual(secret_copy['count'], "[length(variables('secretAliases'))]")
        self.assertEqual(secret_copy['input'], {
            'eceSecretName': f'[{alias}]',
            'secretName': f"[format('{{0}}-{{1}}', parameters('clusterName'), {alias})]",
            'secretLocation': f"[format('{{0}}/secrets/{{1}}-{{2}}', variables('vaultUri'), parameters('clusterName'), {alias})]",
        })
        encoded = json.dumps(template)
        self.assertNotIn('WitnessStorageKey', encoded)
        self.assertNotIn('listKeys(', encoded)

    def test_private_iot_hub_and_isolated_aks_pools(self):
        hub, = find(self.compiled['infra/edge-ai-iot/iot-hub.bicep'], 'Microsoft.Devices/IotHubs')
        self.assertEqual(hub['properties']['publicNetworkAccess'], 'Disabled')
        self.assertIs(hub['properties']['disableLocalAuth'], True)
        template = self.compiled['infra/edge-ai-iot/aks-arc-cluster.bicep']
        connected, = find(template, 'Microsoft.Kubernetes/connectedClusters')
        self.assertIs(connected['properties']['oidcIssuerProfile']['enabled'], True)
        self.assertIs(connected['properties']['securityProfile']['workloadIdentity']['enabled'], True)
        cluster, = find(template, 'Microsoft.HybridContainerService/provisionedClusterInstances')
        config = cluster['properties']
        self.assertEqual(config['cloudProviderProfile']['infraNetworkProfile']['vnetSubnetIds'], [parameter('logicalNetworkId')])
        self.assertEqual(default_value(template, config['controlPlane']['vmSize']), 'Standard_A4_v2')
        pools = {p['name']: p for p in config['agentPoolProfiles']}
        self.assertEqual(set(pools), {'workload', 'inference'})
        for pool in pools.values():
            self.assertEqual(default_value(template, pool['vmSize']), 'Standard_D8s_v3')
        self.assertEqual(pools['inference']['nodeTaints'], ['sku=inference:NoSchedule'])
        self.assertEqual(pools['workload']['nodeTaints'], [])

    def test_container_insights_metrics_transform_uses_nonempty_namespace(self):
        template = self.compiled['infra/edge-ai-iot/aks-insights.bicep']
        dcr, = find(template, 'Microsoft.Insights/dataCollectionRules')
        flow, = [flow for flow in dcr['properties']['dataFlows'] if 'Microsoft-InsightsMetrics' in flow['streams']]
        self.assertEqual(flow['transformKql'],
                         "[replace(variables('transforms').InsightsMetrics, '{{namespaces}}', variables('namespaceList'))]")
        variables = template['variables']
        source = re.fullmatch(r"\[variables\('([^']+)'\)\]", variables['transforms'])
        self.assertIsNotNone(source)
        transform = variables[source.group(1)]['InsightsMetrics']
        self.assertIn('iif(isnotempty(tostring(dims.k8sNamespace)), '
                      'tostring(dims.k8sNamespace), tostring(dims.pvcNamespace))', transform)
        self.assertNotIn('coalesce(', transform.lower())

    def test_container_insights_extension_uses_managed_identity_and_covers_tainted_nodes(self):
        template = self.compiled['infra/edge-ai-iot/aks-insights.bicep']
        extension, = find(template, 'Microsoft.KubernetesConfiguration/extensions')
        workspace, = find(template, 'Microsoft.OperationalInsights/workspaces')
        self.assertEqual(extension['name'], 'azuremonitor-containers')
        self.assertEqual(extension['condition'],
                         "[and(and(parameters('enableContainerInsights'), parameters('deployExtension')), "
                         "not(empty(parameters('extensionVersion'))))]")
        self.assertEqual(extension['location'], parameter('location'))
        self.assertEqual(extension['identity']['type'], 'SystemAssigned')
        properties = extension['properties']
        settings = properties['configurationSettings']
        self.assertEqual(settings['amalogs.useAADAuth'], 'true')
        self.assertEqual(settings['amalogs.scheduleOnTaintedNodes'], 'true')
        workspace_id = f"resourceId('{workspace['type']}', {workspace['name'][1:-1]})"
        self.assertEqual(settings['logAnalyticsWorkspaceResourceID'], f'[{workspace_id}]')
        customer_id = f"[reference({workspace_id}, '{workspace['apiVersion']}').customerId]"
        self.assertEqual(properties['configurationProtectedSettings'], {
            'omsagent.secret.key': '<not_used>',
            'omsagent.secret.wsid': customer_id,
            'amalogs.secret.key': '<not_used>',
            'amalogs.secret.wsid': customer_id,
        })

    def test_foundry_pinning_and_private_direct_ingestion(self):
        template = self.compiled['infra/edge-ai-iot/foundry-extensions.bicep']
        extensions = find(template, 'Microsoft.KubernetesConfiguration/extensions')
        self.assertEqual({r['properties']['extensionType'] for r in extensions}, {'Microsoft.Foundry', 'Microsoft.CertManagement'})
        for extension in extensions:
            self.assertIs(extension['properties']['autoUpgradeMinorVersion'], False)
            self.assertIn('parameters(', extension['properties']['version'])
        monitoring = self.compiled['infra/edge-ai-iot/private-monitoring.bicep']
        dcr, = find(monitoring, 'Microsoft.Insights/dataCollectionRules')
        dce, = find(monitoring, 'Microsoft.Insights/dataCollectionEndpoints')
        self.assertEqual(dcr['kind'], 'Direct')
        self.assertEqual(dce['properties']['networkAcls']['publicNetworkAccess'], 'Disabled')
