#!/usr/bin/env python3
"""Print the lowest versions that the modules allow, as KEY=VALUE lines.

  minimum_versions.py [--override] [FOLDER]

It reads required_version and every "hashicorp/<name>" provider with a ">= X" constraint from the
.tf files of the modules, and keeps the highest lower bound of each, padded to X.Y.Z:

  terraform=1.11.0
  aws=6.0.0
  ...

With FOLDER, such as a test fixture, the modules are FOLDER and every local module it calls, so
each fixture is tested at the minimum of what it uses. Without it, they are modules/*.

With --override, it prints a Terraform override file that pins those provider versions.
"""
import glob
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")


def padded(v):
    parts = v.split(".")
    return ".".join(parts + ["0"] * (3 - len(parts)))


def key(v):
    return tuple(int(p) for p in v.split("."))


def module_tree(folder, seen=None):
    """folder and every folder its local module sources ("./..." or "../...") name, recursively."""
    seen = set() if seen is None else seen
    folder = os.path.realpath(folder)
    if folder in seen:
        return seen
    seen.add(folder)
    for path in glob.glob(os.path.join(folder, "*.tf")):
        for src in re.findall(r'^\s*source\s*=\s*"(\.\.?/[^"]*)"', open(path).read(), re.M):
            module_tree(os.path.join(folder, src), seen)
    return seen


def minimums(folder=None):
    if folder is None:
        paths = sorted(glob.glob(os.path.join(ROOT, "modules", "*", "*.tf")))
    else:
        if not os.path.isdir(folder):
            sys.exit(f"no folder {folder}")
        paths = sorted(p for d in module_tree(folder) for p in glob.glob(os.path.join(d, "*.tf")))
    found = {}
    for path in paths:
        text = open(path).read()
        pairs = [("terraform", v) for v in re.findall(r'required_version\s*=\s*">=\s*([\d.]+)"', text)]
        pairs += re.findall(r'source\s*=\s*"hashicorp/(\w+)"\s*\n\s*version\s*=\s*">=\s*([\d.]+)"', text)
        for name, v in pairs:
            v = padded(v)
            if name not in found or key(v) > key(found[name]):
                found[name] = v
    if "terraform" not in found:
        sys.exit("no required_version found")
    return found


def main(argv):
    args = argv[1:]
    override = args[:1] == ["--override"]
    if override:
        args = args[1:]
    if len(args) > 1 or (args and args[0].startswith("-")):
        sys.exit(__doc__)
    found = minimums(args[0] if args else None)
    if override:
        print("# Made by tests/integration/minimum_versions.py: the lowest provider versions the modules allow.")
        print("terraform {\n  required_providers {")
        for name, v in sorted(found.items()):
            if name != "terraform":
                print(f'    {name} = {{\n      source  = "hashicorp/{name}"\n      version = "{v}"\n    }}')
        print("  }\n}")
    else:
        for name, v in found.items():
            print(f"{name}={v}")


if __name__ == "__main__":
    main(sys.argv)
