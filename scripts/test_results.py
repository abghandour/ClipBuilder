#!/usr/bin/env python3
"""Reads what a test run did, for scripts/test.sh.

  test_results.py pending <xcresult> [--listed <enumeration.json>] [--expected <ids file>]
  test_results.py existing <enumeration.json> <ids file>

`existing` prints the identifiers of the file that are still in the app's tests.
`pending`:

Prints the identifiers that did not pass, one per line: those that failed and,
with a list of what should have run, those that never ran or never finished
(a crash, a freeze, the app was quit). Why goes to stderr. Exit 0 when the
results could be read, 2 when they could not.
"""
import json
import os
import subprocess
import sys

TARGET = "ClipBuilderTests/"
DONE = {"Passed", "Skipped", "Expected Failure"}


def outcomes(tree):
    """Identifier -> (result, first failure message) for every test case."""
    found = {}

    def message(node):
        if node.get("nodeType") == "Failure Message":
            return node.get("name")
        for child in node.get("children", []):
            text = message(child)
            if text:
                return text
        return None

    def walk(node):
        if node.get("nodeType") == "Test Case" and node.get("nodeIdentifier"):
            key = TARGET + node["nodeIdentifier"]
            result = node.get("result") or "unknown"
            # Listed twice (the app was started again): one that did not pass counts.
            if key not in found or found[key][0] in DONE:
                found[key] = (result, message(node))
            return
        for child in node.get("children", []):
            walk(child)

    for node in tree.get("testNodes", []):
        walk(node)
    return found


def listed(enumeration):
    return {test["identifier"] for plan in enumeration["values"] for test in plan["enabledTests"]}


def pending(found, expected=None):
    """(identifier, why) for everything that did not pass."""
    missing = [(key, text or result) for key, (result, text) in found.items() if result not in DONE]
    if expected is not None:
        missing += [(key, "never ran or never finished") for key in expected if key not in found]
    return sorted(missing)


def main(arguments):
    if len(arguments) == 3 and arguments[0] == "existing":
        known = listed(json.load(open(arguments[1])))
        for line in open(arguments[2]):
            if line.strip() in known:
                print(line.strip())
            elif line.strip():
                print(f"  {line.strip()} is not a test any more", file=sys.stderr)
        return 0
    if len(arguments) < 2 or arguments[0] != "pending":
        print(__doc__, file=sys.stderr)
        return 2
    options = dict(zip(arguments[2::2], arguments[3::2]))
    if not os.path.isdir(arguments[1]):
        return 2
    read = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", arguments[1], "--compact"],
                          capture_output=True, text=True)
    try:
        found = outcomes(json.loads(read.stdout))
        expected = None
        if "--listed" in options:
            expected = listed(json.load(open(options["--listed"])))
        if "--expected" in options:
            expected = {line.strip() for line in open(options["--expected"]) if line.strip()}
    except (ValueError, KeyError, OSError) as error:
        print(f"could not read the results: {error}", file=sys.stderr)
        return 2
    # No results at all is a build that failed, not a run that passed.
    if not found and expected is None:
        return 2
    for key, why in pending(found, expected):
        print(key)
        print(f"  {key.removeprefix(TARGET)}: {' '.join(why.split())[:300]}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
