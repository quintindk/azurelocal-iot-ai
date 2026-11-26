"""Validate local documentation and reviewed diagram pairs without rendering images."""

from collections import Counter
from html import unescape
from pathlib import Path
import re
import struct
import subprocess
import sys
import unicodedata
import unittest
from urllib.parse import unquote, urlsplit
from xml.etree import ElementTree as ET
import zlib


ROOT = Path(__file__).resolve().parents[1]
DIAGRAMS = ROOT / 'docs/diagrams'
ARTICLE = ROOT / 'docs/article/edge-iot-ai.md'
LINTER = Path.home() / '.config/opencode/skills/drawio-diagram/scripts/lint_diagram.py'
STEMS = ('governed-localbox-topology', 'edge-iot-ai-dataflow')
BANNED = (
    'load-bearing', 'worth stating plainly', "here's the honest truth",
    'the real tension', 'carry the argument', 'certainly',
    'it is important to note', 'in conclusion',
)
FENCE = re.compile(r'^ {0,3}(`{3,}|~{3,})(.*)$')
INLINE_CODE = re.compile(r'(?<!`)(`+)(?!`).*?(?<!`)\1(?!`)')
LABEL = r'((?:\\.|[^\[\]\\]|\[(?:\\.|[^\[\]\\])*\])*)'
LINK_START = re.compile(r'(?<![\\])!?\[' + LABEL + r'\]\(')
LINK_REFERENCE = re.compile(r'^ {0,3}\[([^\]\n]+)\]:\s*(?:<([^>]+)>|(\S+))')
IMAGE_ATTR = re.compile(r'\b(?:source|lightbox)\s*=\s*"([^"\n]+)"')
ATX = re.compile(r'^ {0,3}#{1,6}\s+(.+?)\s*#*\s*$')
SETEXT = re.compile(r'^ {0,3}(?:=+|-+)\s*$')


def prose_lines(text):
    """Preserve line numbering while ignoring fenced examples and comments."""
    text = re.sub(r'<!--.*?-->', lambda match: '\n' * match[0].count('\n'), text, flags=re.S)
    fence = None
    for line in text.splitlines():
        match = FENCE.match(line)
        if fence:
            if match and match[1].startswith(fence) and not match[2].strip():
                fence = None
            yield ''
        elif match:
            fence = match[1]
            yield ''
        else:
            yield line


def destination(line, start):
    """Extract an inline destination, allowing escaped and balanced parentheses."""
    index = start
    while index < len(line) and line[index].isspace():
        index += 1
    begin = index
    angle = line[begin:begin + 1] == '<'
    if angle:
        index += 1
        begin = index
    depth = 0
    while index < len(line):
        char = line[index]
        if char == '\\' and index + 1 < len(line):
            index += 2
            continue
        if angle and char == '>':
            break
        if not angle:
            if not depth and (char == ')' or char.isspace()):
                break
            if char == '(':
                depth += 1
            elif char == ')':
                depth -= 1
        index += 1
    if index == len(line) or depth:
        return None
    return re.sub(r'\\([^\w\s])', r'\1', line[begin:index])


def local_links(text):
    for number, line in enumerate(prose_lines(text), 1):
        code_spans = [match.span() for match in INLINE_CODE.finditer(line)]
        for match in LINK_START.finditer(line):
            if not any(a <= match.start() < b for a, b in code_spans):
                yield number, destination(line, match.end())
        for match in IMAGE_ATTR.finditer(line):
            if not any(a <= match.start() < b for a, b in code_spans):
                yield number, match[1]


def heading_slug(text):
    text = re.sub(r'<[^>]+>', '', text)
    text = re.sub(r'!?\[' + LABEL + r'\]\([^)]*\)', r'\1', text)
    text = re.sub(r'(?<!\w)[_*]+|[_*]+(?!\w)', '', unescape(text)).strip().lower()
    return ''.join('-' if char.isspace() else char for char in text
                   if char in '-_' or char.isspace() or unicodedata.category(char)[0] in 'LMN')


def headings(path):
    slugs = set()
    repeats = Counter()
    previous = ''
    for line in prose_lines(path.read_text(encoding='utf-8')):
        match = ATX.match(line)
        if match or (SETEXT.match(line) and previous and not previous.startswith(('#', '|', '>', '-', '*'))):
            base = heading_slug(match[1] if match else previous)
            slug = base
            while slug in slugs:
                repeats[base] += 1
                slug = f'{base}-{repeats[base]}'
            slugs.add(slug)
        previous = line.strip()
    return slugs


def article_words(text):
    """Count whitespace-delimited visible words, including headings and tables."""
    cleaned = '\n'.join(prose_lines(text))
    cleaned = re.sub(r'^ {0,3}\[[^\]\n]+\]:[^\n]*$', '', cleaned, flags=re.M)
    cleaned = re.sub(r'!\[' + LABEL + r'\]\([^\n)]*\)', '', cleaned)
    cleaned = re.sub(r'\[' + LABEL + r'\]\([^\n)]*\)', r'\1', cleaned)
    cleaned = re.sub(r'\[' + LABEL + r'\]\[[^\]\n]*\]', r'\1', cleaned)
    cleaned = re.sub(r'^\s*\|(?:\s*:?-+:?\s*\|)+\s*$', '', cleaned, flags=re.M)
    return sum(any(char.isalnum() for char in token) for token in cleaned.replace('|', ' ').split())


def png_ihdr(path):
    # Read only the 33-byte signature and IHDR, never the raster or preview.
    with path.open('rb') as stream:
        header = stream.read(33)
    if len(header) != 33 or header[:8] != b'\x89PNG\r\n\x1a\n' or header[8:16] != b'\x00\x00\x00\rIHDR':
        raise AssertionError(f'{path.name}: invalid PNG signature or IHDR')
    if zlib.crc32(header[12:29]) != struct.unpack('>I', header[29:33])[0]:
        raise AssertionError(f'{path.name}: PNG IHDR checksum differs')
    width, height, depth, colour, compression, filtering, interlace = struct.unpack('>IIBBBBB', header[16:29])
    valid_depths = {0: {1, 2, 4, 8, 16}, 2: {8, 16}, 3: {1, 2, 4, 8}, 4: {8, 16}, 6: {8, 16}}
    if not (0 < width < 2**31 and 0 < height < 2**31 and depth in valid_depths.get(colour, ())
            and compression == filtering == 0 and interlace in (0, 1)):
        raise AssertionError(f'{path.name}: invalid PNG dimensions or encoding fields')
    return width, height


def gif_frame_counts(path):
    """Count image and Graphic Control blocks without matching compressed pixels."""
    data = path.read_bytes()
    if len(data) < 14 or data[:6] != b'GIF89a':
        raise AssertionError(f'{path.name}: invalid GIF89a header')

    def colour_table_size(flags):
        return 3 * 2 ** ((flags & 7) + 1) if flags & 0x80 else 0

    def skip_sub_blocks(offset):
        while offset < len(data) and data[offset]:
            offset += 1 + data[offset]
        return offset + 1

    offset = 13 + colour_table_size(data[10])
    frames = controls = 0
    while offset < len(data):
        marker = data[offset]
        if marker == 0x3B and offset == len(data) - 1:
            return frames, controls
        if marker == 0x2C and offset + 10 < len(data):
            frames += 1
            offset = skip_sub_blocks(offset + 11 + colour_table_size(data[offset + 9]))
        elif marker == 0x21 and offset + 2 < len(data):
            if data[offset + 1] == 0xF9:
                if data[offset + 2] != 4 or data[offset + 7:offset + 8] != b'\0':
                    raise AssertionError(f'{path.name}: invalid Graphic Control Extension')
                controls += 1
            offset = skip_sub_blocks(offset + 2)
        else:
            break
    raise AssertionError(f'{path.name}: invalid GIF blocks or missing trailer')


def scene_size(graph):
    """Calculate the cropped Draw.io scene extent for these uncompressed canvases."""
    rectangles = []
    for cell in graph.findall('./root/mxCell'):
        geometry = cell.find('mxGeometry')
        if geometry is None:
            continue
        if cell.get('vertex') == '1' and cell.get('parent') == '1':
            x, y, width, height = (float(geometry.get(name, '0')) for name in ('x', 'y', 'width', 'height'))
            rectangles.append((x, y, x + width, y + height))
        for point in geometry.findall('Array/mxPoint'):
            x, y = (float(point.get(name, '0')) for name in ('x', 'y'))
            rectangles.append((x, y, x, y))
    left, top, right, bottom = zip(*rectangles)
    return max(right) - min(left), max(bottom) - min(top)


def diagram_cells(stem):
    return {node.attrib['id']: node for node in ET.parse(DIAGRAMS / f'{stem}.drawio').findall('.//mxCell')}


def ancestor_ids(cells, node_id):
    visited = {node_id}
    while parent := cells[node_id].get('parent'):
        if parent in visited:
            raise AssertionError(f'Draw.io parent cycle at {parent}')
        visited.add(parent)
        yield parent
        node_id = parent


def diagram_bounds(cells, node_id):
    geometry = cells[node_id].find('mxGeometry')
    x, y, width, height = (float(geometry.get(key, '0')) for key in ('x', 'y', 'width', 'height'))
    for parent in ancestor_ids(cells, node_id):
        container = cells[parent].find('mxGeometry')
        if container is not None:
            x += float(container.get('x', '0'))
            y += float(container.get('y', '0'))
    return x, y, x + width, y + height


def contains(outer, inner):
    return outer[0] <= inner[0] < inner[2] <= outer[2] and outer[1] <= inner[1] < inner[3] <= outer[3]


def overlaps(first, second):
    return all(max(first[i], second[i]) < min(first[i + 2], second[i + 2]) for i in (0, 1))


class DocsAndDiagramsTests(unittest.TestCase):
    def test_relative_links_and_heading_fragments(self):
        files = [ROOT / 'README.md', ROOT / 'NOTICE.md', *sorted((ROOT / 'docs').rglob('*.md'))]
        count = 0
        errors = []
        for source in files:
            for number, link in local_links(source.read_text(encoding='utf-8')):
                where = f'{source.relative_to(ROOT)}:{number}'
                if link is None:
                    errors.append(f'{where}: malformed inline destination')
                    continue
                parsed = urlsplit(link)
                if parsed.scheme or parsed.netloc:
                    continue
                count += 1
                path = unquote(parsed.path)
                target = (source.parent / path).resolve() if path else source
                if not target.is_relative_to(ROOT) or not target.exists():
                    errors.append(f'{where}: missing local target {link!r}')
                elif parsed.fragment and (target.suffix.lower() != '.md' or unquote(parsed.fragment) not in headings(target)):
                    errors.append(f'{where}: missing heading fragment {link!r}')
        self.assertEqual(errors, [], '\n'.join(errors))
        self.assertGreater(count, 0)
        print(f'Checked {count} relative links across {len(files)} Markdown files.', flush=True)

    def test_diagram_pairs_and_png_headers(self):
        self.assertEqual({path.stem for path in DIAGRAMS.glob('*.png')}, set(STEMS))
        self.assertEqual({path.stem for path in DIAGRAMS.glob('*.drawio')}, set(STEMS))
        for stem in STEMS:
            with self.subTest(diagram=stem):
                root = ET.parse(DIAGRAMS / f'{stem}.drawio').getroot()
                self.assertEqual(root.tag, 'mxfile')
                diagram, = root.findall('diagram')
                self.assertEqual(diagram.get('id'), stem)
                graph = diagram.find('mxGraphModel')
                actual = png_ihdr(DIAGRAMS / f'{stem}.png')
                # Draw.io exports the cropped graph rather than pageWidth/pageHeight.
                # Allow a few pixels for stroke bounds, antialiasing and rounding.
                for pixels, canvas in zip(actual, scene_size(graph)):
                    self.assertAlmostEqual(pixels, 2 * canvas, delta=12)
                description = (DIAGRAMS / f'{stem}.md').read_text(encoding='utf-8')
                self.assertEqual([link for _, link in local_links(description)].count(f'./{stem}.png'), 2)
                for node in root.iter():
                    self.assertNotEqual(node.tag.rsplit('}', 1)[-1].lower(), 'foreignobject')
                    style = set(node.get('style', '').lower().split(';'))
                    self.assertFalse(style.intersection({'html=1', 'whitespace=wrap'}))
                print(f'{stem}: valid PNG IHDR ({actual[0]} × {actual[1]}) and matching 2× Draw.io extent.', flush=True)

    def test_topology_keeps_shared_endpoints_outside_edge_spoke(self):
        cells = diagram_cells('governed-localbox-topology')
        # The reviewed file is flat. Assert rendered containment as well as XML ancestry.
        spoke = diagram_bounds(cells, 'spoke')
        platform_subnet = diagram_bounds(cells, 'platform-pe-net')
        for node_id, service in (('pe-monitor', 'AMPLS'), ('pe-acr', 'ACR')):
            with self.subTest(endpoint=service):
                self.assertEqual(' '.join(cells[node_id].get('value', '').split()), f'{service} private endpoint')
                self.assertNotIn('spoke', set(ancestor_ids(cells, node_id)))
                endpoint = diagram_bounds(cells, node_id)
                self.assertTrue(contains(platform_subnet, endpoint))
                self.assertFalse(overlaps(spoke, endpoint))

    def test_dataflow_has_distinct_registry_and_application_storage(self):
        cells = diagram_cells('edge-iot-ai-dataflow')
        for node_id, label in (
            ('app', 'Workload node pool'), ('model-registry', 'Local OCI model registry'),
            ('pvc', 'Local block RWO PVC'), ('storage', 'Encrypted SMB 3.1.1 share'),
        ):
            self.assertEqual(cells[node_id].get('value'), label)
        relationships = {frozenset((cell.get('source'), cell.get('target'))) for cell in cells.values()
                         if cell.get('edge') == '1'}
        self.assertIn(frozenset(('model-registry', 'pvc')), relationships)
        self.assertIn(frozenset(('agent', 'storage')), relationships)
        for model_component in ('model-registry', 'pvc', 'model'):
            self.assertNotIn(frozenset((model_component, 'storage')), relationships)
        app_pool = diagram_bounds(cells, 'app')
        self.assertTrue(contains(app_pool, diagram_bounds(cells, 'pvc')))
        self.assertFalse(overlaps(app_pool, diagram_bounds(cells, 'storage')))

    def test_drawio_linter_when_available(self):
        if not LINTER.is_file():
            self.skipTest('Draw.io skill linter is not installed')
        for stem in STEMS:
            with self.subTest(diagram=stem):
                proc = subprocess.run([sys.executable, str(LINTER), str(DIAGRAMS / f'{stem}.drawio')],
                                      text=True, capture_output=True, timeout=60)
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                print(proc.stdout + proc.stderr, end='', flush=True)

    def test_article_word_count_and_style(self):
        text = ARTICLE.read_text(encoding='utf-8')
        count = article_words(text)
        self.assertIn(count, range(2400, 3801))
        prose = ' '.join(text.casefold().replace('’', "'").split())
        for phrase in BANNED:
            with self.subTest(phrase=phrase):
                self.assertNotRegex(prose, rf'\b{re.escape(phrase)}\b')

        body, heading, references = text.partition('\n## References\n')
        self.assertTrue(heading, 'Article has no References section')
        evidence = 'docs/evidence/governed-localbox-validation.md'
        evidence_url = f'https://github.com/quintindk/azurelocal-iot-ai/blob/main/{evidence}'
        self.assertIn(evidence_url, {url for _, url in local_links(body)})
        self.assertIn(evidence_url, {url for _, url in local_links(references)})
        self.assertTrue((ROOT / evidence).is_file())

        gif = DIAGRAMS / 'edge-iot-ai-dataflow.gif'
        gif_url = f'https://raw.githubusercontent.com/quintindk/azurelocal-iot-ai/main/docs/diagrams/{gif.name}'
        self.assertIn(gif_url, {url for _, url in local_links(body)})
        self.assertTrue(gif.is_file())
        frames, controls = gif_frame_counts(gif)
        self.assertGreaterEqual(frames, 2)
        self.assertGreaterEqual(controls, 2)

        destinations = list(local_links(text))
        for number, line in enumerate(prose_lines(text), 1):
            match = LINK_REFERENCE.match(line)
            if match:
                destinations.append((number, match[2] or match[3]))
        for number, url in destinations:
            self.assertTrue(url and url.startswith('https://') and urlsplit(url).netloc,
                            f'{ARTICLE.name}:{number}: expected an absolute HTTPS link, got {url!r}')
        print(f'Article: {count} visible words, {len(destinations)} HTTPS destinations, no banned phrases.', flush=True)
