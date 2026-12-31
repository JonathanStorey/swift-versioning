#!/usr/bin/env python3
"""Checks what the Swift tests wrote against independent implementations.

Schemas are checked against JSON Schema draft 2020-12, and the patches in the
"patches" folder are applied as RFC 6902 says.

Each fixture holds a schema, values that must validate and values that must
not. The schema must be a valid 2020-12 schema, and it must reach the same
verdicts as
JSONSchema.contains(_:), including the "uuid" format. Run it after
`swift test` with JSON_SCHEMA_FIXTURES set to the same folder.
"""

import json
import pathlib
import sys

import jsonpatch
from jsonschema import Draft202012Validator

DIALECT = "https://json-schema.org/draft/2020-12/schema"


def anchors(schema) -> list:
    """Every "$anchor" in the document, which 2020-12 requires to be unique."""
    if isinstance(schema, dict):
        own = [schema["$anchor"]] if isinstance(schema.get("$anchor"), str) else []
        return own + [name for value in schema.values() for name in anchors(value)]
    if isinstance(schema, list):
        return [name for value in schema for name in anchors(value)]
    return []


def check_patches(folder: str) -> list:
    failures = []
    for path in sorted(pathlib.Path(folder).glob("patches/*.json")):
        for index, case in enumerate(json.loads(path.read_text(encoding="utf-8"))):
            try:
                result = jsonpatch.apply_patch(case["old"], case["patch"])
            except Exception as error:  # a pointer or a test that fails
                failures.append(f"{path.stem} {index}: {type(error).__name__}: {error}")
                continue
            if result != case["new"]:
                failures.append(f"{path.stem} {index}: gives {json.dumps(result)}, not {json.dumps(case['new'])}")
    return failures


def main(folder: str) -> int:
    files = sorted(pathlib.Path(folder).glob("*.json"))
    if not files:
        print(f"No fixtures in {folder}. Did the tests run with JSON_SCHEMA_FIXTURES set?")
        return 1

    failures = check_patches(folder)
    for path in files:
        fixture = json.loads(path.read_text())
        name, schema = fixture["name"], fixture["schema"]
        if schema.get("$schema") != DIALECT:
            failures.append(f"{name}: does not declare {DIALECT}")
        try:
            Draft202012Validator.check_schema(schema)
        except Exception as error:  # SchemaError, with the reason
            failures.append(f"{name}: not a valid 2020-12 schema: {error}")
        names = anchors(schema)
        if len(set(names)) != len(names):
            failures.append(f"{name}: repeats an $anchor: {names}")
        validator = Draft202012Validator(schema, format_checker=Draft202012Validator.FORMAT_CHECKER)
        for value in fixture["valid"]:
            if not validator.is_valid(value):
                failures.append(f"{name}: should accept {json.dumps(value)}")
        for value in fixture["invalid"]:
            if validator.is_valid(value):
                failures.append(f"{name}: should refuse {json.dumps(value)}")

    for failure in failures:
        print(failure)
    print(f"Checked {len(files)} fixtures, {len(failures)} failures.")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
