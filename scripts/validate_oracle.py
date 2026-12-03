"""Independent interoperability checks. Requires gdstk==1.0.2, numpy==2.5.5.
Run after `moon build --target js --release`; all artifacts stay under validation/runs.
"""
from pathlib import Path
import sys, json, subprocess, math, random, hashlib, datetime, shutil
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / '.tools/python'))
import gdstk
import numpy as np
NODE = shutil.which('node') or r'D:\Development Tools\Node\node.exe'
OUT = ROOT / 'validation/runs' / datetime.datetime.now().strftime('%Y%m%d-%H%M%S-%f')
OUT.mkdir(parents=True)
records = []

def cli(*args, success=True):
    command = [NODE, str(ROOT / 'scripts/gds.mjs'), *map(str, args)]
    result = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, encoding='utf-8', timeout=30)
    records.append(dict(command=command, exit_code=result.returncode, stdout=result.stdout, stderr=result.stderr))
    (OUT / 'commands.json').write_text(json.dumps(records, indent=2), encoding='utf-8')
    if success:
        assert result.returncode == 0, records[-1]
        return json.loads(result.stdout)
    assert result.returncode != 0, records[-1]
    assert 'error' in (result.stdout + result.stderr), records[-1]


def canonical(points):
    points = [tuple(round(float(v), 5) for v in p) for p in points]
    if len(points) > 1 and points[0] == points[-1]:
        points.pop()
    sequences = []
    for seq in (points, points[::-1]):
        sequences.extend(tuple(seq[i:] + seq[:i]) for i in range(len(seq)))
    return min(sequences)


def oracle_polygons(cell, scale):
    return sorted((p.layer, p.datatype, canonical(p.points * scale)) for p in cell.get_polygons(include_paths=False))


def moon_polygons(flat):
    return sorted((p['layer'], p['datatype'], canonical([(v['x'], v['y']) for v in p['points']])) for p in flat['layout']['polygons'])


def compare_case(source):
    gold = gdstk.read_gds(source)
    top = next(c for c in gold.cells if c.name == 'TOP')
    scale = gold.unit / gold.precision
    model = cli('inspect', source)
    assert model['top_cells'] == ['TOP']
    assert math.isclose(model['library']['user_unit'], gold.precision / gold.unit, rel_tol=1e-14)
    assert math.isclose(model['library']['precision'], gold.precision, rel_tol=1e-14)
    flat = cli('flatten', source, 'TOP')
    assert moon_polygons(flat) == oracle_polygons(top, scale), source.name
    window_count = 0
    # Derive windows from the independent gdstk vertices, with a small margin
    # to avoid testing cross-engine rounding at an exact DBU boundary here.
    expected_polygons = top.get_polygons(include_paths=False)
    for p in expected_polygons[:3]:
        corner = p.points[0] * scale
        lo, hi = corner - 0.25, corner + 0.25
        expected = []
        for candidate in expected_polygons:
            if (candidate.layer, candidate.datatype) != (p.layer, p.datatype):
                continue
            coords = candidate.points * scale
            if np.all(coords.min(axis=0) <= hi) and np.all(coords.max(axis=0) >= lo):
                expected.append((candidate.layer, candidate.datatype, canonical(coords)))
        queried = cli('query', source, 'TOP', p.layer, p.datatype, *lo, *hi)
        actual = moon_polygons({'layout': queried})
        assert actual == sorted(expected), (source.name, lo, hi)
        assert all(hit['instance_path'].startswith('TOP/') for hit in queried['polygons'])
        window_count += 1
    # Use gdstk polygon Boolean intersection for positive-area windows.
    # Keep fixed margins around every vertex and avoid tangent-only cases:
    # closed-set contacts are covered by integer-coordinate MoonBit fixtures.
    for p in expected_polygons[:3]:
        coords = p.points * scale
        center = coords.mean(axis=0)
        for offset in (np.array([0.0, 0.0]), coords[0] - center):
            lo, hi = center + offset - 0.25, center + offset + 0.25
            rectangle = gdstk.rectangle(lo, hi)
            expected = []
            for candidate in expected_polygons:
                if (candidate.layer, candidate.datatype) != (p.layer, p.datatype):
                    continue
                vertices = candidate.points * scale
                pieces = gdstk.boolean(gdstk.Polygon(vertices), rectangle, "and", precision=1e-6)
                if pieces:
                    expected.append((candidate.layer, candidate.datatype, canonical(vertices)))
            queried = cli('query', source, 'TOP', p.layer, p.datatype, *lo, *hi, '--geometry')
            actual = moon_polygons({'layout': queried})
            assert actual == sorted(expected), (source.name, lo, hi, 'geometry')
    expected_area = sum(p.area() * scale * scale for p in top.get_polygons(include_paths=False))
    assert math.isclose(flat['polygon_area_sum'], expected_area, rel_tol=1e-9, abs_tol=1e-6)
    labels = top.get_labels()
    expected_labels = sorted((l.text, l.layer, l.texttype, tuple(round(float(v * scale), 5) for v in l.origin)) for l in labels)
    actual_labels = sorted((l['text'], l['layer'], l['texttype'], (round(l['origin']['x'], 5), round(l['origin']['y'], 5))) for l in flat['layout']['labels'])
    assert actual_labels == expected_labels, source.name
    # Independently compare orientation, scale and reflection as well as origins.
    for a, b in zip(flat['layout']['labels'], labels):
        assert a['reflection'] == b.x_reflection
        assert math.isclose(a['magnification'], b.magnification, rel_tol=1e-12)
        delta = (a['angle'] - math.degrees(b.rotation) + 180) % 360 - 180
        assert abs(delta) < 1e-9
    if flat['layout']['polygons']:
        coordinates = [p.points * scale for p in top.get_polygons(include_paths=False)]
        all_points = np.concatenate(coordinates)
        expected_bounds = [all_points[:,0].min(), all_points[:,1].min(), all_points[:,0].max(), all_points[:,1].max()]
        actual_bounds = [flat['polygon_bounds'][k] for k in ['min_x','min_y','max_x','max_y']]
        assert np.allclose(actual_bounds, expected_bounds, atol=1e-6, rtol=1e-12)
    for operation in ('roundtrip', 'create'):
        output = OUT / f'{source.stem}-{operation}.gds'
        if operation == 'create':
            model_file = OUT / f'{source.stem}.json'
            model_file.write_text(json.dumps(model['library']), encoding='utf-8')
            cli(operation, model_file, output)
        else:
            cli(operation, source, output)
        readback = gdstk.read_gds(output)
        out_top = next(c for c in readback.cells if c.name == 'TOP')
        assert oracle_polygons(out_top, readback.unit / readback.precision) == oracle_polygons(top, scale)
        assert math.isclose(readback.unit, gold.unit, rel_tol=1e-14)
        assert math.isclose(readback.precision, gold.precision, rel_tol=1e-14)
        original_cells = {c.name: c for c in gold.cells}
        for cell in readback.cells:
            original = original_cells[cell.name]
            for group in ['polygons', 'paths', 'labels', 'references']:
                old, new = getattr(original, group), getattr(cell, group)
                assert len(old) == len(new)
                assert [e.get_gds_property(1) for e in old] == [e.get_gds_property(1) for e in new]
        assert cli('inspect', output)['library'] == model['library']
    # The public CLI must refuse clobbering a valid output.
    output = OUT / f'{source.stem}-roundtrip.gds'
    before = output.read_bytes()
    cli('roundtrip', source, output, success=False)
    assert output.read_bytes() == before
    return flat, window_count


def generate(seed):
    rng = random.Random(seed)
    lib = gdstk.Library(name=f'ORACLE_{seed}', unit=1e-6, precision=1e-9)
    leaf, middle, top = lib.new_cell('LEAF'), lib.new_cell('MID'), lib.new_cell('TOP')
    for layer in range(1, 4):
        x, y = rng.randint(-20, 20), rng.randint(-20, 20)
        polygon = gdstk.Polygon([(x, y), (x + 3, y), (x + 2, y + 4), (x - 1, y + 2)], layer=layer, datatype=seed % 7)
        polygon.set_gds_property(1, f'fixture-{seed}')
        leaf.add(polygon)
    leaf.add(gdstk.Label('GDSII', (2, 3), layer=9, texttype=2, rotation=0.2, magnification=0.5))
    middle.add(gdstk.Reference(leaf, origin=(11, -7), rotation=rng.choice([0, math.pi/2, math.pi/3]), magnification=rng.choice([0.5, 1, 2]), x_reflection=bool(seed % 2), columns=3, rows=2, spacing=(20, 30)))
    top.add(gdstk.Reference(middle, origin=(-5, 8), rotation=rng.choice([math.pi/2, -math.pi/4, 0]), magnification=rng.choice([0.5, 2, 3]), x_reflection=bool(seed % 3)))
    top.add(gdstk.Reference(leaf, origin=(50, 30), rotation=math.pi/6))
    path = OUT / f'oracle-{seed}.gds'
    lib.write_gds(path)
    return path


def paths_case():
    lib = gdstk.Library(name='PATHS')
    leaf, top = lib.new_cell('LEAF'), lib.new_cell('TOP')
    for index, ends in enumerate(['flush', 'round', 'extended', (2, 3)]):
        for absolute in [False, True]:
            leaf.add(gdstk.FlexPath([(0, index * 10), (7, index * 10), (7, index * 10 + 5)], 0.5, ends=ends, simple_path=True, scale_width=not absolute, layer=index + 1, datatype=int(absolute)))
    top.add(gdstk.Reference(leaf, origin=(10, 20), rotation=math.pi/2, x_reflection=True, magnification=3))
    source = OUT / 'paths.gds'
    lib.write_gds(source)
    flat, _ = compare_case(source)
    gold = gdstk.read_gds(source)
    expected = next(c for c in gold.cells if c.name == 'TOP').get_paths()
    scale = gold.unit / gold.precision
    assert len(expected) == len(flat['layout']['paths']) == 8
    for p, q in zip(expected, flat['layout']['paths']):
        assert np.allclose(p.spine() * scale, [(v['x'], v['y']) for v in q['points']], atol=1e-7)
        assert np.allclose(p.widths() * scale, q['width'], atol=1e-7)


def malformed_cases(source):
    data = source.read_bytes()
    mutations = [b'', data[:2], data[:-1], data + b'\x00\x04\x04\x00', b'\x00\x03' + data[2:]]
    # Alter HEADER datatype, not only corrupt file length.
    changed = bytearray(data); changed[3] = 3; mutations.append(bytes(changed))
    for i, payload in enumerate(mutations):
        bad = OUT / f'malformed-{i}.gds'; bad.write_bytes(payload)
        cli('inspect', bad, success=False)
    cli('flatten', source, 'MISSING', success=False)
    cli('flatten', source, 'TOP', 2, success=False)
    cli('flatten', source, 'TOP', '1.5', success=False)
    model = cli('inspect', source)['library']
    model['cells'][0]['polygons'][0]['layer'] = 1.5
    fractional = OUT / 'fractional-model.json'
    fractional.write_text(json.dumps(model), encoding='utf-8')
    cli('create', fractional, OUT / 'fractional.gds', success=False)
    assert not (OUT / 'fractional.gds').exists()


def main():
    window_cases = 0
    for seed in range(20):
        _, count = compare_case(generate(seed))
        window_cases += count
    paths_case()
    malformed_cases(OUT / 'oracle-0.gds')
    paths = [p for folder in ['src', 'cmd', 'scripts', 'examples'] for p in (ROOT / folder).rglob('*') if p.is_file() and '__pycache__' not in p.parts and p.name != 'pkg.generated.mbti']
    paths += [ROOT / 'moon.mod']
    sources = {p.relative_to(ROOT).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(paths)}
    report = dict(status='PASS', gdstk=gdstk.__version__, seed_cases=20, path_cases=8, window_cases=window_cases, geometry_window_cases=2*window_cases, invocations=len(records), source_sha256=sources,
                  scope='gdstk-generated nested arrays and transforms; polygon vertices/area and bounding-box and geometric window hits, label origins, PATH spine/width; MoonBit-written GDS read by gdstk; malformed input and clobber refusal')
    (OUT / 'report.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
    print(json.dumps({'status': 'PASS', 'report': str(OUT / 'report.json'), 'invocations': len(records)}))

if __name__ == '__main__':
    main()
