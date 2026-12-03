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
    return dict(array_instances=32767**2, gds_bytes=gds.stat().st_size,
                sha256=hashlib.sha256(gds.read_bytes()).hexdigest(), request=args[3:], result=result, geometry=geometry,
                preview=dict(file=preview.relative_to(ROOT).as_posix(), view_box=svg.get("viewBox"),
                             polygons=len(shapes), sha256=hashlib.sha256(original).hexdigest()))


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
    stream_padding = check_stream_padding(gds)
    binary_transport = check_binary_transport()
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
                  window=window, stream_padding=stream_padding, binary_transport=binary_transport,
                  oracle=oracle_report)
    (OUT / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"PASS {OUT / 'report.json'}")


if __name__ == "__main__":
    if not sys.flags.optimize:
        main()
    else:
        raise SystemExit("Run with Python assertions enabled for the interoperability checks")
