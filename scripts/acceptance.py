"""Build and verify the shipped example, MoonBit tests and gdstk interoperability."""
from pathlib import Path
import datetime
import hashlib
import json
import os
import struct
import subprocess
import sys
import xml.etree.ElementTree as ET

import gdstk

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "validation/runs" / datetime.datetime.now().strftime("acceptance-%Y%m%d-%H%M%S-%f")
OUT.mkdir(parents=True)
COMMANDS = []


def record(args, *, expected=0):
    result = subprocess.run(args, cwd=ROOT, capture_output=True, timeout=180)
    stdout = result.stdout.decode("utf-8", errors="replace")
    stderr = result.stderr.decode("utf-8", errors="replace")
    COMMANDS.append(dict(command=list(map(os.fspath, args)), exit_code=result.returncode,
                         stdout=stdout, stderr=stderr))
    (OUT / "commands.json").write_text(json.dumps(COMMANDS, indent=2), encoding="utf-8")
    print(f"[{result.returncode}] {' '.join(map(os.fspath, args))}", flush=True)
    if result.returncode != expected:
        raise RuntimeError(stdout + stderr)
    return stdout


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def cli(*args, expected=0):
    return record(["node", "scripts/gds.mjs", *args], expected=expected)


def check_large_window():
    model = json.loads((ROOT / "examples/chip.json").read_text(encoding="utf-8-sig"))
    leaf, tile, top = model["cells"]
    leaf["paths"].clear()
    leaf["labels"].clear()
    leaf["polygons"][0]["properties"] = [{"attribute": 7, "value": "metal"}]
    top["references"] = top["references"][:1]
    tile["references"][0].update(columns=32767, rows=32767,
        column_span={"x": 39_320_400, "y": 0}, row_span={"x": 0, "y": 32_767_000})
    model_path = OUT / "large-array.json"
    model_path.write_text(json.dumps(model, indent=2), encoding="utf-8")
    gds = OUT / "large-array.gds"
    cli("create", model_path, gds)
    full = json.loads(cli("flatten", gds, "TOP", expected=1))
    require("array instance count exceeds flatten budget" in full["error"], "expected full expansion budget failure")
    args = ["query", gds, "TOP", "1", "0", "1200", "1000", "2000", "1400"]
    result = json.loads(cli(*args, "150"))
    require(len(result["polygons"]) == 1, "window did not return exactly one polygon")
    polygon = result["polygons"][0]
    require(polygon["instance_path"] == "TOP/0:TILE[0,0]/0:UNIT[1,1]", "wrong array provenance")
    expected = [(1200, 1000), (2000, 1000), (2000, 1400), (1200, 1400), (1200, 1000)]
    require([(p["x"], p["y"]) for p in polygon["points"]] == expected, "wrong array instance points")
    require(result["visited_instances"] == 3 and result["work_used"] <= 150, "sublinear traversal did not fit budget")
    geometry = json.loads(cli(*args, "150", "--geometry"))
    require(geometry["polygons"] == result["polygons"], "geometry filtering lost large-array hit")
    require(geometry["work_used"] <= 150, "geometry filtering exceeded large-array budget")
    budget = json.loads(cli(*args, "2", expected=1))
    require("polygon window resource budget exceeded" in budget["error"], "missing window budget diagnostic")

    preview = OUT / "large-array-window.svg"
    render = ["node", "scripts/render-svg.mjs", gds, "TOP"]
    view = ["--window", "1", "0", "1300", "1100", "1900", "1300"]
    summary = json.loads(record([*render, preview, *view, "150"]))
    require(summary["polygons"] == 1, "wrong window preview count")
    svg = ET.parse(preview).getroot()
    ns = {"svg": "http://www.w3.org/2000/svg"}
    require(svg.get("viewBox") == "1300 -1300 600 200", "wrong window preview viewport")
    clip = svg.find("svg:clipPath/svg:rect", ns)
    require(clip is not None and clip.attrib == dict(x="1300", y="1100", width="600", height="200"),
            "missing window clip rectangle")
    group = svg.find("svg:g", ns)
    require(group is not None and group.get("clip-path") == "url(#window)", "missing window clip")
    shapes = group.findall("svg:polygon", ns)
    require(len(shapes) == 1 and shapes[0].get("points") == "1200,1000 2000,1000 2000,1400 1200,1400 1200,1000",
            "window preview did not preserve the full hit polygon")
    require(shapes[0].findtext("svg:title", namespaces=ns) ==
            "TOP/0:TILE[0,0]/0:UNIT[1,1] (UNIT) layer 1/0", "missing window preview provenance")
    original = preview.read_bytes()
    record([*render, preview, *view, "150"], expected=1)
    require(preview.read_bytes() == original and "Output already exists" in COMMANDS[-1]["stderr"],
            "window preview changed an existing output")
    failed = OUT / "failed-window.svg"
    record([*render, failed, *view, "2"], expected=1)
    require(not failed.exists() and "resource budget exceeded" in COMMANDS[-1]["stderr"],
            "window preview budget failure produced output or lacked a diagnostic")
    record([*render, failed, "--window", "1", "0", "1300", "1100", "1300", "1300"], expected=1)
    require(not failed.exists() and "positive width and height" in COMMANDS[-1]["stderr"],
            "degenerate viewport produced output or lacked a diagnostic")
    empty = OUT / "empty-window.svg"
    record([*render, empty, "--window", "9", *view[2:], "150"])
    require(ET.parse(empty).find(".//svg:polygon", ns) is None, "empty window produced geometry")
    fragment = check_window_fragment(gds, view[1:], expected)
    batch = check_window_batch(gds)
    multi_layer = check_multi_layer_window(gds)
    return dict(array_instances=32767**2, gds_bytes=gds.stat().st_size,
                sha256=hashlib.sha256(gds.read_bytes()).hexdigest(), request=args[3:], result=result, geometry=geometry,
                fragment=fragment, batch=batch, multi_layer=multi_layer,
                preview=dict(file=preview.relative_to(ROOT).as_posix(), view_box=svg.get("viewBox"),
                             polygons=len(shapes), sha256=hashlib.sha256(original).hexdigest()))


def check_window_batch(source):
    windows = [
        dict(min_x=1300.5, min_y=1100, max_x=1900, max_y=1300),
        dict(min_x=-300, min_y=-300, max_x=-100, max_y=-100),
        dict(min_x=39_319_201, min_y=32_766_001, max_x=39_319_202, max_y=32_766_002),
    ]
    windows.append(windows[0])
    manifest = OUT / "window-batch.json"
    manifest.write_text(json.dumps(windows, indent=2), encoding="utf-8")
    request = ["query-batch", source, "TOP", "1", "0", manifest]
    batch = json.loads(cli(*request, "--geometry"))
    require(len(batch["results"]) == len(windows), "batch lost windows")
    paths = [[p["instance_path"] for p in result["polygons"]] for result in batch["results"]]
    require(paths == [["TOP/0:TILE[0,0]/0:UNIT[1,1]"], [], ["TOP/0:TILE[0,0]/0:UNIT[32766,32766]"],
                      ["TOP/0:TILE[0,0]/0:UNIT[1,1]"]], "unexpected ordered batch paths")
    separate_work = 0
    for window, result in zip(windows, batch["results"]):
        individual = json.loads(cli("query", source, "TOP", "1", "0",
                                    *map(str, window.values()), "--geometry"))
        separate_work += individual["work_used"]
        individual["work_used"] += 1 - batch["index_work_used"]
        require(individual == result, "batch query did not preserve individual results")
    require(batch["work_used"] == batch["index_work_used"] + sum(r["work_used"] for r in batch["results"]),
            "batch budget accounting mismatch")
    require(batch["work_used"] < separate_work, "batch did not reduce work")
    require(json.loads(cli(*request, str(batch["work_used"]), "--geometry")) == batch,
            "batch changed at its exact budget")
    failed = json.loads(cli(*request, str(batch["work_used"] - 1), "--geometry", expected=1))
    require("resource budget exceeded" in failed["error"] and "results" not in failed,
            "batch failure returned partial results")
    invalid = OUT / "window-batch-invalid.json"
    invalid.write_text(json.dumps([windows[0], dict(min_x=1, min_y=2, max_x=0, max_y=3)]), encoding="utf-8")
    failed = json.loads(cli(*request[:-1], invalid, expected=1))
    require("invalid polygon query window" in failed["error"] and "results" not in failed,
            "invalid window returned partial results")
    for name, value, message in [
        ("empty", [], "at least one window"),
        ("object", windows[0], "must be a JSON array"),
        ("missing-coordinate", [{"min_x": 0}], "missing request field: min_y"),
    ]:
        invalid = OUT / f"window-batch-{name}.json"
        invalid.write_text(json.dumps(value), encoding="utf-8")
        failed = json.loads(cli(*request[:-1], invalid, expected=1))
        require(message in failed["error"], f"missing batch diagnostic for {name}")
    return dict(paths=paths, work_used=batch["work_used"], separate_work=separate_work,
                index_work_used=batch["index_work_used"], input=manifest.relative_to(ROOT).as_posix())


def require_fragment_rejection(source, bounds, output, message, *budget):
    cli("extract", source, "TOP", *bounds, output, *budget, expected=1)
    require(not output.exists() and message in COMMANDS[-1]["stderr"],
            f"missing rejection without output: {message}")


def check_multi_layer_window(source):
    window = dict(min_x=1550, min_y=1100, max_x=1580, max_y=1150)
    empty = dict(min_x=-2, min_y=-2, max_x=-1, max_y=-1)
    layers = [dict(layer=2, datatype=0), dict(layer=1, datatype=0)]
    bounds_file = OUT / "multi-layer-windows.json"
    filter_file = OUT / "multi-layer-selection.json"
    bounds_file.write_text(json.dumps([window, empty]), encoding="utf-8")
    filter_file.write_text(json.dumps(layers), encoding="utf-8")
    request = ["query-layers", source, "TOP", filter_file, bounds_file]
    summary = json.loads(cli(*request, "150", "--geometry"))
    hits, miss = summary["results"]
    require([p["layer"] for p in hits["polygons"]] == [1, 2] and not miss["polygons"],
            "multi-layer window did not retain ordered hits and empty windows")
    separate = [json.loads(cli("query-batch", source, "TOP", str(layer["layer"]), "0", bounds_file, "--geometry"))
                for layer in reversed(layers)]
    expected = [polygon for result in separate for polygon in result["results"][0]["polygons"]]
    require(hits["polygons"] == expected, "multi-layer hits differ from individual layer queries")
    separate_work = sum(result["work_used"] for result in separate)
    require(summary["work_used"] < separate_work, "multi-layer query did not share traversal work")
    invalid = OUT / "multi-layer-duplicate.json"
    invalid.write_text(json.dumps([layers[0], layers[0]]), encoding="utf-8")
    rejected = json.loads(cli(*request[:3], invalid, bounds_file, expected=1))
    require("duplicate polygon window layer filter" in rejected["error"], "duplicate filter accepted")
    return dict(layers=[p["layer"] for p in hits["polygons"]], shared_work=summary["work_used"],
                separate_work=separate_work, windows_file=bounds_file.relative_to(ROOT).as_posix(),
                layers_file=filter_file.relative_to(ROOT).as_posix())


def check_window_fragment(source, bounds, expected):
    fragment = OUT / "large-array-window.gds"
    summary = json.loads(cli("extract", source, "TOP", *bounds, fragment, "150"))
    data = fragment.read_bytes()
    require(summary["bytes"] == len(data), "fragment byte count mismatch")
    original = gdstk.read_gds(source)
    extracted = gdstk.read_gds(fragment)
    require(extracted.unit == original.unit and extracted.precision == original.precision,
            "fragment changed database units")
    require(len(extracted.cells) == 1 and extracted.cells[0].name == "TOP", "wrong fragment cell")
    cell = extracted.cells[0]
    require(not (cell.paths or cell.labels or cell.references), "unexpected fragment elements")
    require(len(cell.polygons) == 1, "expected exactly one fragment polygon")
    polygon = cell.polygons[0]
    require((polygon.layer, polygon.datatype) == (1, 0), "fragment changed layer or datatype")
    require((polygon.get_gds_property(7) or "").rstrip("\x00") == "metal", "fragment lost property")
    scale = extracted.unit / extracted.precision
    require([tuple(round(v * scale, 8) for v in point) for point in polygon.points] == expected[:-1],
            "fragment lost or clipped vertices")
    cli("extract", source, "TOP", *bounds, fragment, "150", expected=1)
    require(fragment.read_bytes() == data and "Output already exists" in COMMANDS[-1]["stderr"],
            "fragment overwrote output")
    require_fragment_rejection(source, bounds, OUT / "fragment-budget.gds", "resource budget exceeded", "2")
    empty = OUT / "fragment-empty.gds"
    cli("extract", source, "TOP", "9", *bounds[1:], empty)
    empty_cells = gdstk.read_gds(empty).cells
    require(len(empty_cells) == 1 and empty_cells[0].name == "TOP" and not empty_cells[0].polygons,
            "empty fragment must contain an empty TOP")
    return dict(bytes=len(data), file=fragment.relative_to(ROOT).as_posix(),
                sha256=hashlib.sha256(data).hexdigest(), vertices_dbu=expected)


def check_fragment_coordinates():
    model = json.loads((ROOT / "examples/chip.json").read_text(encoding="utf-8-sig"))
    leaf, _, top = model["cells"]
    model["cells"] = [leaf, top]
    leaf["polygons"] = leaf["polygons"][:1]
    polygon = leaf["polygons"][0]
    polygon["kind"] = "box"
    top["references"] = top["references"][:1]
    reference = top["references"][0]
    reference.update(cell="UNIT", angle=90.0)

    def make_source(name):
        model_path = OUT / f"fragment-{name}.json"
        model_path.write_text(json.dumps(model), encoding="utf-8")
        path = OUT / f"fragment-{name}-source.gds"
        cli("create", model_path, path)
        return path

    output = OUT / "fragment-rotated.gds"
    cli("extract", make_source("rotated"), "TOP", "1", "0", "-400", "0", "0", "800", output)
    rotated = gdstk.read_gds(output)
    ring = [tuple(round(v * rotated.unit / rotated.precision, 8) for v in point)
            for point in rotated.cells[0].polygons[0].points]
    require(ring == [(0, 0), (0, 800), (-400, 800), (-400, 0)], "wrong quarter-turn BOX vertices")
    reference.update(angle=0.0, is_array=True, columns=4, column_span={"x": 5, "y": 0})
    require_fragment_rejection(make_source("fractional"), ["1", "0", "0", "0", "804", "400"],
                               OUT / "fragment-fractional.gds", "not an integer DBU at TOP/0:UNIT")
    reference.update(is_array=False, columns=1, column_span={"x": 0, "y": 0},
                     origin={"x": 2147483647, "y": 0})
    require_fragment_rejection(make_source("overflow"), ["1", "0", "2147483647", "0", "2147484447", "400"],
                               OUT / "fragment-overflow.gds", "outside Int32 at TOP/0:UNIT")
    reference.update(is_array=True, origin={"x": 0, "y": 0}, columns=260, column_span={"x": 260, "y": 0})
    polygon["properties"] = [{"attribute": 7, "value": "A" * 65529}]
    require_fragment_rejection(make_source("oversize"), ["1", "0", "0", "0", "1060", "400"],
                               OUT / "fragment-oversize.gds", "fragment exceeds 16 MiB")
    reference.update(columns=4000, column_span={"x": 4000, "y": 0})
    polygon["properties"] = [{"attribute": i, "value": "A"} for i in range(1, 128)]
    require_fragment_rejection(make_source("record-limit"), ["1", "0", "0", "0", "4800", "400"],
                               OUT / "fragment-record-limit.gds", "fragment exceeds 1000000 records")

    reference.update(is_array=False, columns=1, column_span={"x": 0, "y": 0})
    polygon.update(kind="boundary", points=[polygon["points"][i] for i in (0, 1, 3, 0)], properties=[])
    source = make_source("triangle")
    bounds = ["1", "0", "700", "350", "790", "390"]
    require(len(json.loads(cli("query", source, "TOP", *bounds))["polygons"]) == 1,
            "triangle fixture must produce a bounding-box hit")
    output = OUT / "fragment-triangle.gds"
    cli("extract", source, "TOP", *bounds, output)
    require(not gdstk.read_gds(output).cells[0].polygons, "fragment included bounding-box-only hit")
    return dict(quarter_turn_vertices_dbu=ring, fractional_rejected=True, overflow_rejected=True,
                oversize_rejected=True, record_limit_rejected=True, bbox_false_positive_excluded=True)


def check_binary_transport():
    def binary_record(kind, data_type, payload=b""):
        return struct.pack(">HBB", len(payload) + 4, kind, data_type) + payload

    def polygon_record(point_count):
        right = point_count - 4
        points = [(x, 0) for x in range(right + 1)] + [(right, 10), (0, 10), (0, 0)]
        xy = b"".join(struct.pack(">ii", x, y) for x, y in points)
        return (binary_record(8, 0) + binary_record(13, 2, struct.pack(">h", 1))
                + binary_record(14, 2, struct.pack(">h", 0))
                + binary_record(16, 3, xy) + binary_record(17, 0))

    dates = struct.pack(">12h", 2000, 1, 1, 0, 0, 0, 2000, 1, 1, 0, 0, 0)
    # Directly construct a normalized stream without exercising the writer first.
    units = bytes.fromhex("3e4189374bc6a7f03944b82fa09b5a54")
    fixture = (binary_record(0, 2, struct.pack(">h", 600)) + binary_record(1, 2, dates)
               + binary_record(2, 6, b"TT") + binary_record(3, 5, units)
               + binary_record(5, 2, dates) + binary_record(6, 6, b"TOP" + bytes(1))
               + polygon_record(200) * 10_330 + polygon_record(146)
               + binary_record(7, 0) + binary_record(4, 0))
    require(len(fixture) == 16 * 1024 * 1024, "binary fixture misses the input limit")
    source = OUT / "input-limit.gds"
    source.write_bytes(fixture)
    query = ["node", "--max-old-space-size=256", "scripts/gds.mjs",
             "query", source, "TOP", "0", "0", "0", "0", "10", "10"]
    result = json.loads(record(query))
    require(result["polygons"] == [] and result["visited_instances"] == 0, "unexpected limit fixture query")
    normalized = OUT / "input-limit-roundtrip.gds"
    result = json.loads(record(["node", "--max-old-space-size=384", "scripts/gds.mjs", "roundtrip", source, normalized]))
    require(result["bytes"] == len(fixture) and normalized.read_bytes() == fixture, "limit fixture changed on roundtrip")
    oversize = OUT / "input-over-limit.gds"
    with oversize.open("wb") as stream:
        stream.truncate(len(fixture) + 1)
    query[4] = oversize
    record(query, expected=1)
    require("16 MiB" in COMMANDS[-1]["stderr"], "missing oversize diagnostic")
    return dict(bytes=len(fixture), sha256=hashlib.sha256(fixture).hexdigest(),
                query_v8_old_heap_mib=256, roundtrip_v8_old_heap_mib=384, byte_identical_roundtrip=True)


def dense_window_fixture():
    model = json.loads((ROOT / "examples/chip.json").read_text(encoding="utf-8-sig"))
    cell = dict(name="TOP", polygons=[], paths=[], labels=[], references=[])
    model["cells"] = [cell]
    for i in range(80):
        x = 300 * i
        ring = [(x + j, 0) for j in range(197)] + [(x + 196, 50), (x, 50), (x, 0)]
        cell["polygons"].append(dict(layer=1, datatype=0, kind="boundary", properties=[],
                                     points=[dict(x=px, y=py) for px, py in ring]))
    source = OUT / "dense-window.json"
    source.write_text(json.dumps(model), encoding="utf-8")
    gds = OUT / "dense-window.gds"
    cli("create", source, gds)
    return gds


def check_dense_window():
    gds = dense_window_fixture()
    args = ["query", gds, "TOP", "1", "0", "9030", "10", "9070", "40"]
    result = json.loads(cli(*args, "18000", "--geometry"))
    expected = json.loads((OUT / "dense-window.json").read_text(encoding="utf-8"))["cells"][0]["polygons"][30]
    require(len(result["polygons"]) == 1, "dense layout did not return exactly one polygon")
    require(result["polygons"][0]["points"] == expected["points"], "dense layout changed selected vertices")
    require(result["work_used"] <= 18000, "dense layout exceeded work threshold")
    return dict(file=gds.relative_to(ROOT).as_posix(), work_used=result["work_used"],
                sha256=hashlib.sha256(gds.read_bytes()).hexdigest())


def check_wide_array():
    lib = gdstk.Library(unit=1e-6, precision=1e-9)
    leaf = lib.new_cell("LEAF")
    leaf.add(gdstk.rectangle((0, 0), (0.4, 0.3), layer=1))
    top = lib.new_cell("TOP")
    top.add(gdstk.Reference(leaf, origin=(-1_800_000, 0), columns=2, rows=2,
                            spacing=(1_500_000, 0.8)))
    source = OUT / "wide-array.gds"
    lib.write_gds(source)
    library = json.loads(cli("inspect", source))["library"]
    ref = next(cell for cell in library["cells"] if cell["name"] == "TOP")["references"][0]
    require(ref.get("array_endpoints") == {
        "column": {"x": 1_200_000_000, "y": 0}, "row": {"x": -1_800_000_000, "y": 1600},
    }, "lost wide array endpoints")
    hit = json.loads(cli("query", source, "TOP", "1", "0", "-299999990", "810",
                         "-299999980", "820", "150", "--geometry"))
    require([p["instance_path"] for p in hit["polygons"]] == ["TOP/0:LEAF[1,1]"],
            "incorrect wide array window instance")
    require(hit["polygons"][0]["points"][0] == {"x": -300_000_000, "y": 800},
            "incorrect wide array world coordinates")

    normalized = OUT / "wide-array-roundtrip.gds"
    cli("roundtrip", source, normalized)
    original = gdstk.read_gds(source)
    rewritten = gdstk.read_gds(normalized)

    def polygon_origins(layout):
        return sorted(tuple(round(v * layout.unit / layout.precision) for v in polygon.bounding_box()[0])
                      for polygon in layout.top_level()[0].get_polygons())

    origins = [(-1_800_000_000, 0), (-1_800_000_000, 800), (-300_000_000, 0), (-300_000_000, 800)]
    require(polygon_origins(original) == polygon_origins(rewritten) == origins, "wide array roundtrip moved instances")
    model = OUT / "wide-array.json"
    model.write_text(json.dumps(library, indent=2), encoding="utf-8")
    created = OUT / "wide-array-from-json.gds"
    cli("create", model, created)
    require(created.read_bytes() == normalized.read_bytes(), "wide endpoint JSON did not roundtrip")
    ref["column_span"]["x"] = 1
    model.write_text(json.dumps(library), encoding="utf-8")
    invalid = OUT / "wide-array-ambiguous.gds"
    cli("create", model, invalid, expected=1)
    require(not invalid.exists() and "cannot specify both spans and wide endpoints" in COMMANDS[-1]["stderr"],
            "conflicting AREF coordinates failed without a clear diagnostic")
    return dict(file=source.relative_to(ROOT).as_posix(), endpoints=ref["array_endpoints"],
                instance_path=hit["polygons"][0]["instance_path"], origins_dbu=origins)


def check_inventory(example, flat):
    inventory = json.loads(cli("inventory", example, "TOP"))
    counts = {}
    for field, kind, code in (("polygons", "boundary", "datatype"),
                              ("paths", "path", "datatype"), ("labels", "text", "texttype")):
        for shape in flat[field]:
            key = (shape["layer"], shape[code], kind)
            counts[key] = counts.get(key, 0) + 1
    expected = [{"layer": layer, "datatype": datatype, "kind": kind, "count": str(counts[layer, datatype, kind])}
                for layer, datatype, kind in sorted(counts)]
    require(inventory["layers"] == expected, "inventory does not match full expansion")
    require(inventory["cell_instances"] == "27" and inventory["reachable_cells"] == 3,
            "example inventory counted wrong cell occurrences")

    model = json.loads((ROOT / "examples/chip.json").read_text(encoding="utf-8-sig"))
    leaf, tile, _ = model["cells"]
    leaf["polygons"] = leaf["polygons"][:1]
    leaf["paths"].clear()
    leaf["labels"].clear()
    reference = tile["references"][0]
    reference.update(columns=32767, rows=32767,
                     column_span={"x": 32767000, "y": 0}, row_span={"x": 0, "y": 32767000})
    model["cells"] = [leaf]
    child = leaf["name"]
    for name in ["LOW", "MID", "TOP"]:
        cell = dict(name=name, polygons=[], paths=[], labels=[], references=[dict(reference, cell=child)])
        model["cells"].append(cell)
        child = name
    model_path = OUT / "inventory-array-model.json"
    model_path.write_text(json.dumps(model, indent=2), encoding="utf-8")
    source = OUT / "inventory-array.gds"
    cli("create", model_path, source)
    summary = json.loads(cli("inventory", source, "TOP", "11"))
    factor = 32767**2
    require(summary["layers"] == [dict(layer=1, datatype=0, kind="boundary", count=str(factor**3))],
            "nested array element count is incorrect")
    require(summary["cell_instances"] == str(sum(factor**n for n in range(4))),
            "nested array cell count is incorrect")
    require(summary["reachable_cells"] == 4 and summary["work_used"] == 11,
            "nested inventory did not use the compact hierarchy")
    rejected = json.loads(cli("inventory", source, "TOP", "10", expected=1))
    require("resource budget exceeded" in rejected["error"] and "layers" not in rejected,
            "inventory exceeded its budget without rejecting the result")
    return dict(example=inventory, nested=summary, fixture=source.relative_to(ROOT).as_posix())


def check_stream_padding(gds):
    canonical = gds.read_bytes()
    require(canonical[-4:] == bytes.fromhex("00040400"), "fixture is missing ENDLIB")
    padding = -len(canonical) % 2048
    require(0 < padding < 2048, "fixture must need padding")
    source = OUT / "padded-stream.gds"
    fixture = canonical + bytes(padding)
    source.write_bytes(fixture)
    args = ("TOP", "1", "0", "1200", "1000", "2000", "1400", "150", "--geometry")
    expected = json.loads(cli("query", gds, *args))
    require(len(expected["polygons"]) == 1, "padding fixture must contain a window hit")
    require(json.loads(cli("query", source, *args)) == expected, "padding changed the window result")
    roundtrip = OUT / "padded-stream-roundtrip.gds"
    cli("roundtrip", source, roundtrip)
    require(roundtrip.read_bytes() == canonical, "roundtrip must omit stream padding")

    cases = {
        "short": (fixture[:-1], "2048-byte boundary"),
        "nonzero": (fixture[:-1] + b"\x01", "nonzero byte after ENDLIB"),
        "extra-block": (fixture + bytes(2048), "2048-byte boundary"),
        "record": (canonical + canonical[-4:] + bytes(padding - 4), "nonzero byte after ENDLIB"),
    }
    for name, (data, message) in cases.items():
        invalid = OUT / f"padded-stream-{name}.gds"
        invalid.write_bytes(data)
        rejected = json.loads(cli("inspect", invalid, expected=1))
        require(message in rejected["error"], f"missing padding diagnostic for {name}")
    return dict(bytes=len(fixture), padding_bytes=padding, sha256=hashlib.sha256(fixture).hexdigest(),
                window_hits=len(expected["polygons"]), rejected=list(cases))


def main():
    moon_version = record(["moon", "version", "--all"]).strip()
    node_version = record(["node", "--version"]).strip()
    record(["moon", "fmt", "--check"])
    for target in ["js", "wasm-gc"]:
        record(["moon", "check", "--target", target])
        record(["moon", "test", "--target", target])
    record(["moon", "build", "--target", "js", "--release"])
    gds = OUT / "chip.gds"
    normalized = OUT / "normalized.gds"
    preview = OUT / "chip.svg"
    cli("create", "examples/chip.json", gds)
    require(gds.read_bytes() == (ROOT / "examples/chip.gds").read_bytes(), "shipped binary differs from generated GDS")
    inspected = json.loads(cli("inspect", gds))
    require(inspected["top_cells"] == ["TOP"], "expected TOP as the sole root")
    require(len(inspected["library"]["cells"]) == 3, "expected three cells")
    result = json.loads(cli("flatten", gds, "TOP"))
    flat = result["layout"]
    require([len(flat[key]) for key in ("polygons", "paths", "labels")] == [48, 24, 24], "wrong element counts")
    require(abs(result["polygon_area_sum"] - 10_560_000) < 1e-6, "wrong polygon area")
    expected_bounds = dict(min_x=0, min_y=-100, max_x=8500, max_y=4400)
    require(all(abs(result["polygon_bounds"][key] - value) < 1e-8 for key, value in expected_bounds.items()), "wrong polygon bounds")
    require(len({p["instance_path"] for p in flat["polygons"]}) == 24, "wrong instance provenance")
    cli("roundtrip", gds, normalized)
    require(normalized.read_bytes() == gds.read_bytes(), "normalized sample changed on rewrite")
    cli("roundtrip", gds, normalized, expected=1)
    require(normalized.read_bytes() == gds.read_bytes(), "existing file was altered")
    output = cli("flatten", gds, "TOP", "2", expected=1)
    require("budget" in json.loads(output)["error"], "missing budget diagnostic")
    malformed = OUT / "truncated.gds"
    malformed.write_bytes(gds.read_bytes()[:-1])
    require("error" in json.loads(cli("inspect", malformed, expected=1)), "missing parse diagnostic")
    record(["node", "scripts/render-svg.mjs", gds, "TOP", preview])
    require(len(ET.parse(preview).findall(".//{http://www.w3.org/2000/svg}polygon")) == 48, "wrong preview polygon count")
    window = check_large_window()
    fragment_coordinates = check_fragment_coordinates()
    stream_padding = check_stream_padding(gds)
    binary_transport = check_binary_transport()
    dense_window = check_dense_window()
    wide_array = check_wide_array()
    inventory = check_inventory(gds, flat)
    oracle = json.loads(record([sys.executable, "scripts/validate_oracle.py"]))
    oracle_report_path = Path(oracle["report"])
    oracle_report = json.loads(oracle_report_path.read_text(encoding="utf-8"))
    require(oracle_report["status"] == "PASS", "oracle verification failed")
    for file, digest in oracle_report["source_sha256"].items():
        require(hashlib.sha256((ROOT / file).read_bytes()).hexdigest() == digest, f"source mismatch: {file}")
    report = dict(status="PASS", moon=moon_version, node=node_version,
                  python=sys.version.split()[0], targets=["js", "wasm-gc"],
                  demo_counts=dict(polygons=48, paths=24, labels=24),
                  demo_polygon_area=10_560_000, demo_polygon_bounds=expected_bounds,
                  example_sha256=hashlib.sha256(gds.read_bytes()).hexdigest(),
                  oracle_report=oracle_report_path.relative_to(ROOT).as_posix(),
                  command_log=(OUT / "commands.json").relative_to(ROOT).as_posix(),
                  window=window, fragment_coordinates=fragment_coordinates,
                  stream_padding=stream_padding, binary_transport=binary_transport, dense_window=dense_window,
                  wide_array=wide_array, inventory=inventory,
                  oracle=oracle_report)
    (OUT / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"PASS {OUT / 'report.json'}")


if __name__ == "__main__":
    if not sys.flags.optimize:
        main()
    else:
        raise SystemExit("Run with Python assertions enabled for the interoperability checks")
