#!/usr/bin/env python3
"""Print the lowest versions that the modules allow, as KEY=VALUE lines.

It reads required_version and every "hashicorp/<name>" provider with a ">= X" constraint from
modules/*/versions.tf and keeps the highest lower bound of each, padded to X.Y.Z:

  terraform=1.11.0
  aws=6.0.0
  ...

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


def minimums():
    found = {}
    for path in sorted(glob.glob(os.path.join(ROOT, "modules", "*", "versions.tf"))):
        text = open(path).read()
        pairs = [("terraform", v) for v in re.findall(r'required_version\s*=\s*">=\s*([\d.]+)"', text)]
        pairs += re.findall(r'source\s*=\s*"hashicorp/(\w+)"\s*\n\s*version\s*=\s*">=\s*([\d.]+)"', text)
        for name, v in pairs:
            v = padded(v)
            if name not in found or key(v) > key(found[name]):
                found[name] = v
    if "terraform" not in found:
        sys.exit("no required_version found in modules/*/versions.tf")
    return found


def main(argv):
    found = minimums()
    if argv[1:] == ["--override"]:
        print("# Made by tests/integration/minimum_versions.py: the lowest provider versions the modules allow.")
        print("terraform {\n  required_providers {")
        for name, v in sorted(found.items()):
            if name != "terraform":
                print(f'    {name} = {{\n      source  = "hashicorp/{name}"\n      version = "{v}"\n    }}')
        print("  }\n}")
    elif argv[1:] == []:
        for name, v in found.items():
            print(f"{name}={v}")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
