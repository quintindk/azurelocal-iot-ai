"""Scan the complete worktree, including files ignored by Git."""

import os
from pathlib import Path
import py_compile
import re
import shutil
import stat
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
UUID = re.compile(r'(?i)(?<![0-9a-f])[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}(?![0-9a-f])')
PLACEHOLDERS = {f'00000000-0000-0000-0000-{value:012d}' for value in (0, 1)}
# Known Microsoft built-in role definition IDs are not tenant or principal IDs.
BUILTIN_ROLES = {
    'f5819b54-e033-4d82-ac66-4fec3cbf3f4c',  # Azure Stack HCI Resource Provider
    '865ae368-6a45-4bd1-8fbf-0d5151f56fc1',  # Azure Local node deployment prerequisite
    'c99c945f-8bd1-4fb1-a903-01460aae6068',  # Azure Local infrastructure deployment prerequisite
    '4633458b-17de-408a-b874-0445c86b69e6',  # Key Vault Secrets User
    '3913510d-42f4-4e42-8a64-420c390055eb',  # Monitoring Metrics Publisher
    '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd',  # Cognitive Services OpenAI User
    'acdd72a7-3385-48ef-bd42-f606fba81ae7',  # Reader
}
SECRET_PATTERNS = [
    re.compile(r'-{5}BEGIN (?:[^\r\n-]+ )?(?:PRIVATE KEY|CERTIFICATE(?: REQUEST)?|PGP PRIVATE KEY BLOCK)-{5}', re.I),
    re.compile(r'\b(?:gh[pousr]_[a-z0-9]{30,}|github_pat_[a-z0-9_]{45,}|AKIA[A-Z0-9]{16})\b', re.I),
    re.compile(r'\beyJ[a-zA-Z0-9_-]{15,}\.[a-zA-Z0-9_-]{15,}\.[a-zA-Z0-9_-]{15,}\b'),
    re.compile(r'\bAccountKey=[a-zA-Z0-9+/=]{32,}'),
    re.compile(r'(?im)^\s*["\x27]?(?:client-secret|clientSecret|password|client-key-data|client-certificate-data|certificate-authority-data)["\x27]?\s*[:=]\s*["\x27]?[a-zA-Z\d+/=_@.!$%^&*-]{12,}["\x27]?\s*[,\r\n]*$'),
    re.compile(r'(?im)^\s*kind\s*:\s*Config\s*$[\s\S]*?^\s*(?:clusters|contexts|current-context)\s*:'),
    re.compile(r'(?m)\bMI[ID][A-Za-z0-9+/]{200,}={0,2}\b'),
]
FORBIDDEN_SUFFIXES = {'.cer', '.crt', '.pem', '.pfx', '.p12', '.der', '.key', '.kubeconfig', '.tfstate', '.pyc'}
FORBIDDEN_PARTS = {'.azure', '.kube', 'inventory', 'live-inventory', 'receipts', 'kubeconfig', 'id_rsa', 'id_ed25519'}


def load_external_denylist_pattern(path=None):
    """Load optional private literal terms from a file outside the worktree."""
    if path is None:
        path = os.environ.get('LOCALBOX_DENYLIST_FILE')
    if path is None:
        return None
    terms = [line.strip() for line in Path(path).read_text(encoding='utf-8').splitlines()]
    terms = [term for term in terms if term and not term.startswith('#')]
    return re.compile('|'.join(map(re.escape, terms)), re.I) if terms else None


def worktree_files():
    for directory, siblings, files in os.walk(ROOT, followlinks=False):
        if Path(directory) == ROOT:
            siblings[:] = [name for name in siblings if name != '.git']
        yield from (Path(directory) / name for name in sorted(files))
        yield from (Path(directory) / name for name in sorted(siblings) if (Path(directory) / name).is_symlink())


def identity_allowed(path, match, line):
    identifier = match.group().lower()
    if identifier in PLACEHOLDERS:
        return path.name.endswith('.example.bicepparam')
    # Grant exceptions only for built-in role literals in a declaration, not a
    # matching GUID in a tenant/principal param, fixture, receipt or JSON file.
    if identifier in BUILTIN_ROLES and path.suffix == '.bicep':
        return bool(re.search(r"\b(?:roleDefinitions'\s*,|var\s+\w*RoleId\s*=)\s*'" + re.escape(identifier) + "'", line, re.I))
    return False


class SanitisationTests(unittest.TestCase):
    def test_external_denylist_blocks_synthetic_identifier(self):
        term = 'example-private-token-placeholder.v1'
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            denylist = base / 'denylist.txt'
            denylist.write_text(f'\n  # ignored-example\n  {term}\n', encoding='utf-8')
            pattern = load_external_denylist_pattern(denylist)
            self.assertIsNone(pattern.search('ignored-example'))
            self.assertIsNone(pattern.search(term.replace('.', '-')))
            tree = base / 'tree'
            tree.mkdir()
            (tree / f'{term.upper()}.txt').touch()
            (tree / 'sample.txt').write_text(f'normal line\n{term.upper()}\n', encoding='utf-8')
            with patch.dict(os.environ, {'LOCALBOX_DENYLIST_FILE': str(denylist)}), patch(f'{__name__}.ROOT', tree):
                with self.assertRaises(AssertionError) as report:
                    self.test_worktree_contains_no_identifiers_credentials_or_inventory()
                self.assertIn('sample.txt:2: prohibited identifier', str(report.exception))
                self.assertIn(f'{term.upper()}.txt: prohibited path', str(report.exception))
            with patch.dict(os.environ, {'LOCALBOX_DENYLIST_FILE': str(base / 'missing.txt')}):
                with self.assertRaises(FileNotFoundError):
                    load_external_denylist_pattern()

    def test_worktree_contains_no_identifiers_credentials_or_inventory(self):
        denylist = load_external_denylist_pattern()
        failures = []
        files = list(worktree_files())
        for path in files:
            relative = path.relative_to(ROOT)
            if not stat.S_ISREG(path.lstat().st_mode):
                failures.append(f'{relative}: symlink or non-regular file')
                continue
            if ((denylist and denylist.search(relative.as_posix()))
                    or FORBIDDEN_PARTS.intersection(part.lower() for part in relative.parts)
                    or path.suffix.lower() in FORBIDDEN_SUFFIXES):
                failures.append(f'{relative}: prohibited path')
            content = path.read_bytes()
            # A single-byte fallback still finds embedded ASCII in binary assets.
            text = content.decode('utf-16' if content.startswith((b'\xfe\xff', b'\xff\xfe')) else 'utf-8', errors='replace')
            for line_no, line in enumerate(text.splitlines(), 1):
                if denylist and denylist.search(line):
                    failures.append(f'{relative}:{line_no}: prohibited identifier')
                if any(not identity_allowed(path, match, line) for match in UUID.finditer(line)):
                    # The test's explicit canonical role registry is not infrastructure input.
                    if path != Path(__file__).resolve() or not re.fullmatch(r"\s*'" + UUID.pattern.replace('(?i)', '') + r"',\s*#.*", line) or any(m.group() not in BUILTIN_ROLES for m in UUID.finditer(line)):
                        failures.append(f'{relative}:{line_no}: unexpected UUID')
            if any(pattern.search(text) for pattern in SECRET_PATTERNS):
                failures.append(f'{relative}: credential or client configuration material')
            if path.suffix.lower() == '.json':
                if re.search(r'(?i)(?:inventory|readback|receipt|resource[-_]export)', path.stem):
                    failures.append(f'{relative}: runtime capture filename')
                if re.search(r'(?i)"(?:etag|systemData|managedFields)"\s*:', text):
                    failures.append(f'{relative}: cloud or cluster readback fields')
        self.assertFalse(failures, '\n' + '\n'.join(failures))
        print(f'Scanned {len(files)} worktree files (excluding Git metadata).', flush=True)

    def test_shell_python_and_powershell_syntax(self):
        paths = sorted(path for path in worktree_files() if path.is_file() and not path.is_symlink())
        shell = [p for p in paths if p.suffix == '.sh']
        python = [p for p in paths if p.suffix == '.py']
        powershell = [p for p in paths if p.suffix == '.ps1']
        for path in shell:
            subprocess.run(['bash', '-n', str(path)], check=True)
        with tempfile.TemporaryDirectory(prefix='edge-pycompile-') as temporary:
            for idx, path in enumerate(python):
                py_compile.compile(str(path), cfile=str(Path(temporary) / f'{idx}.pyc'), doraise=True)
        pwsh = shutil.which('pwsh')
        if pwsh:
            parser = '$t=$e=$null; [void][System.Management.Automation.Language.Parser]::ParseFile($env:PS_VALIDATE_PATH, [ref]$t, [ref]$e); if ($e.Count) { $e; exit 1 }'
            for path in powershell:
                subprocess.run([pwsh, '-NoProfile', '-NonInteractive', '-Command', parser], check=True,
                               env={**os.environ, 'PS_VALIDATE_PATH': str(path)})
        print(f'Syntax: {len(shell)} Bash, {len(python)} Python, {len(powershell) if pwsh else 0} PowerShell' +
              ('.' if pwsh else ' (pwsh unavailable).'), flush=True)
