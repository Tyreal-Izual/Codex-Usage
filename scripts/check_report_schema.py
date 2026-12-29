"""Validate locally generated report bodies against the pinned Agent Speed v1 schema."""
import json
from math import ceil
from pathlib import Path
import sys

def check_model_fixture(model):
    """Only for the two-client catalogue test. Real windows may have any mix."""
    clients = sorted((row["source"], row["requests"]) for row in model.get("harnessRequests", []))
    if model["requests"] != 2 or clients != [("claudeCode", 1), ("codex", 1)] or model["output"] != 7:
        raise ValueError(f"Incorrect client breakdown for {model['id']}: {clients}")


def check(folder):
    from jsonschema import Draft202012Validator

    root = Path(__file__).resolve().parents[1]
    schema = json.loads((root / "tests/fixtures/report-schema-v1.json").read_bytes())
    validator = Draft202012Validator(schema)
    catalogue = {m["id"] for m in json.loads((root / "backend/model-prices.json").read_bytes())["models"]}
    batches = ceil(len(catalogue) / 16)
    for prefix, count in (("sample", 256), ("signed", batches), ("local", batches)):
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
                for model in report["models"]:
                    check_model_fixture(model)
                    models.append(model["id"])
                for source in report["sources"]:
                    if source["delta"]["requests"] != len(report["models"]):
                        raise ValueError(f"Incorrect per-client total in {path}")
                requests += report["delta"]["requests"]
        if prefix != "sample" and (len(models) != len(catalogue) or set(models) != catalogue
                                   or requests != 2 * len(catalogue)):
            raise ValueError(f"Missing or duplicated models or requests in {prefix} reports")
        print(f"{prefix} passed v1 validation ({count} reports)")


if __name__ == "__main__":
    check(Path(sys.argv[1]))
