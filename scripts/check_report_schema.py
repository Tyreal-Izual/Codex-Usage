"""Validate locally generated report bodies against the pinned Agent Speed v1 schema."""
import json
from pathlib import Path
import sys

from jsonschema import Draft202012Validator


def check(folder):
    root = Path(__file__).resolve().parents[1]
    schema = json.loads((root / "tests/fixtures/report-schema-v1.json").read_bytes())
    validator = Draft202012Validator(schema)
    catalogue = {m["id"] for m in json.loads((root / "model-prices.json").read_bytes())["models"]}
    for prefix, count in (("sample", 256), ("signed", 14), ("local", 14)):
        files = list(folder.glob(f"{prefix}-*.json"))
        if len(files) != count:
            raise ValueError(f"Expected {count} {prefix} reports, found {len(files)}")
        models = []
        requests = 0
        for path in files:
            data = path.read_bytes()
            report = json.loads(data)
            validator.validate(report)
            if len(data) > 16384:
                raise ValueError(f"Oversized report in {path}")
            if prefix != "sample":
                models.extend(m["id"] for m in report["models"])
                requests += report["delta"]["requests"]
        if prefix != "sample" and (len(models) != len(catalogue) or set(models) != catalogue
                                   or requests != 2 * len(catalogue)):
            raise ValueError(f"Missing or duplicated models or requests in {prefix} reports")
        print(f"{prefix} passed v1 validation ({count} reports)")


if __name__ == "__main__":
    check(Path(sys.argv[1]))
