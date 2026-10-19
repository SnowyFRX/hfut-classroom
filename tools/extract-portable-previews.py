"""Extract screenshots saved by the portable Flutter integration test."""
import argparse
import base64
import json
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("report", type=Path)
parser.add_argument("output", type=Path)
args = parser.parse_args()
report = json.loads(args.report.read_text(encoding="utf-8"))
if "screenshots" not in report and "response" in report:
    report = json.loads(report["response"])
args.output.mkdir(parents=True, exist_ok=True)
for name, data in report.pop("screenshots", {}).items():
    (args.output / f"{name}.png").write_bytes(base64.b64decode(data))
(args.output / "verification.json").write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
print(args.output)
