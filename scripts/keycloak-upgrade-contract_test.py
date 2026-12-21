"""Exercise rendered Keycloak server, CRD and cross-namespace Operator contracts."""
from copy import deepcopy
import json
from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
CORE_CHART = 'charts/platform-orchestrator'
OPERATOR_CHART = 'charts/keycloak-operator'
SERVER_INDEX = 'sha256:787cf57bff6f1b363a17e15bb87e08b9807159c67c22dc643cf794b740157504'
OPERATOR_INDEX = 'sha256:17d3de5aec1e6620717fd9db55c73bc61b8650a8c8586f53de2bfecb9ff95df6'
SERVER_DEFAULTS = {'kc.operator.keycloak.image', 'RELATED_IMAGE_KEYCLOAK'}
OLD_SERVER = '26.8.1@sha256:79c623a22abacf3fe6c00a5fb30f5b7843d717b234033b80995891c06116d244'
OLD_OPERATOR = '26.8.1@sha256:2f80ad73eaddbf2420e0b235cfe72ec568d053823f1ef4e3ff80b73d0984a0bc'


def render(chart, *flags):
    raw = subprocess.check_output(['helm', 'template', 'contract', str(ROOT / chart),
        '--namespace', 'operator-contract', *flags], timeout=30)
    return parse_manifest(raw)


def parse_manifest(raw):
    encoded = subprocess.check_output(['yq', '-o=json', '.', '-'], input=raw, timeout=30).decode()
    decoder = json.JSONDecoder()
    documents = []
    while encoded.strip():
        document, end = decoder.raw_decode(encoded.lstrip())
        if document:
            documents.append(document)
        encoded = encoded.lstrip()[end:]
    return documents


def only(items, label):
    items = list(items)
    if len(items) != 1:
        raise ValueError(f'expected exactly one {label}')
    return items[0]


def check_image_pins(core, operator):
    keycloak = only((item for item in core if item['kind'] == 'Keycloak'), 'Keycloak resource')
    spec = keycloak['spec']
    if (spec.get('unsupported') or {}).get('podTemplate'):
        raise ValueError('Keycloak pod template can override spec.image')
    deployment = only((item for item in operator if item['kind'] == 'Deployment'
                       and item['metadata']['name'] == 'keycloak-operator'), 'Keycloak Operator Deployment')
    containers = deployment['spec']['template']['spec']['containers']
    container = only((item for item in containers if item['name'] == 'keycloak-operator'),
                     'Keycloak Operator container')
    if container.get('envFrom'):
        raise ValueError('Keycloak Operator image defaults must be explicit')
    defaults = [item for item in container.get('env', [])
                if {'keycloak', 'image'} <= set(re.split(r'[._-]', item['name'].lower()))]
    if sorted(item['name'] for item in defaults) != sorted(SERVER_DEFAULTS):
        raise ValueError('unexpected Keycloak Operator image defaults')
    images = {
        'Keycloak.spec.image': spec.get('image'),
        'keycloak-operator.image': container.get('image'),
        **{item['name']: item.get('value') for item in defaults},
    }
    for name, image in images.items():
        expected = OPERATOR_INDEX if name == 'keycloak-operator.image' else SERVER_INDEX
        if not image or not re.fullmatch(r'[^@\s]+:26\.8\.4@' + expected, image):
            raise ValueError(f'{name} must pin the Keycloak 26.8.4 index {expected}')
    return images


class KeycloakUpgradeContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.operator = render(OPERATOR_CHART)
        cls.core = render(CORE_CHART)

    def test_upgrade_preserves_pinned_server_operator_and_defaults(self):
        self.assertEqual(check_image_pins(self.core, self.operator),
                         check_image_pins(render(CORE_CHART, '--is-upgrade'),
                                          render(OPERATOR_CHART, '--is-upgrade')))

    def test_upgrade_rejects_stale_values_at_each_image_source(self):
        for chart, key, old_tag, failure in (
            (CORE_CHART, 'keycloak.image.tag', OLD_SERVER, 'Keycloak.spec.image'),
            (OPERATOR_CHART, 'image.tag', OLD_OPERATOR, 'keycloak-operator.image'),
            (OPERATOR_CHART, 'keycloakImage.tag', OLD_SERVER, 'kc.operator.keycloak.image'),
        ):
            with self.subTest(key=key):
                overridden = render(chart, '--is-upgrade', '--set-string', f'{key}={old_tag}')
                core, operator = ((overridden, self.operator) if chart == CORE_CHART
                                  else (self.core, overridden))
                with self.assertRaisesRegex(ValueError, re.escape(failure)):
                    check_image_pins(core, operator)

    def test_upgrade_rejects_different_digest_with_the_release_tag(self):
        core = render(CORE_CHART, '--is-upgrade', '--set-string',
                      'keycloak.image.tag=26.8.4@sha256:' + '0' * 64)
        with self.assertRaisesRegex(ValueError, r'Keycloak\.spec\.image'):
            check_image_pins(core, self.operator)

    def test_upgrade_rejects_stale_related_image_even_with_correct_primary_default(self):
        operator = deepcopy(self.operator)
        deployment = next(item for item in operator if item['kind'] == 'Deployment')
        env = deployment['spec']['template']['spec']['containers'][0]['env']
        related = next(item for item in env if item['name'] == 'RELATED_IMAGE_KEYCLOAK')
        related['value'] = 'quay.io/keycloak/keycloak:' + OLD_SERVER
        with self.assertRaisesRegex(ValueError, 'RELATED_IMAGE_KEYCLOAK'):
            check_image_pins(self.core, operator)

    def test_existing_and_new_crd_versions_remain_served(self):
        crds = {item['metadata']['name']: item for item in self.operator
                if item['kind'] == 'CustomResourceDefinition'}
        self.assertEqual(set(crds), {'keycloaks.k8s.keycloak.org',
            'keycloakrealmimports.k8s.keycloak.org', 'keycloakoidcclients.k8s.keycloak.org',
            'keycloaksamlclients.k8s.keycloak.org'})
        for name, crd in crds.items():
            versions = crd['spec']['versions']
            self.assertEqual(sum(bool(version['storage']) for version in versions), 1, name)
            if name in ('keycloaks.k8s.keycloak.org', 'keycloakrealmimports.k8s.keycloak.org'):
                self.assertTrue(any(v['name'] == 'v2alpha1' and v['served'] for v in versions))
                self.assertTrue(any(v['name'] == 'v2beta1' and v['served'] for v in versions))

    def test_controller_bindings_follow_operator_namespace(self):
        bindings = [item for item in self.operator if item['kind'] == 'ClusterRoleBinding']
        self.assertEqual(len(bindings), 6)
        for binding in bindings:
            for subject in binding['subjects']:
                self.assertEqual(subject['namespace'], 'operator-contract')
                self.assertEqual(subject['name'], 'keycloak-operator')
        deployment = next(item for item in self.operator if item['kind'] == 'Deployment')
        controllers = [env['value'] for env in deployment['spec']['template']['spec']['containers'][0]['env']
                       if env['name'].endswith('CONTROLLER_NAMESPACES')]
        self.assertEqual(controllers, ['JOSDK_ALL_NAMESPACES'] * 4)

    def test_core_keeps_legacy_api_and_uses_patched_server(self):
        resource = next(item for item in self.core if item['kind'] == 'Keycloak')
        self.assertEqual(resource['apiVersion'], 'k8s.keycloak.org/v2alpha1')
        self.assertEqual(resource['spec']['instances'], 1)
        self.assertFalse(resource['spec']['startOptimized'])


if __name__ == '__main__':
    unittest.main()
