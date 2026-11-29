#!/usr/bin/env python3
"""Static checks of the template files, before any Zabbix server is involved.

- every file is a Zabbix 7.0 export with templates
- every uuid is a UUIDv4 in Zabbix format (32 hex, no dashes) and unique across all files
- every trigger expression points at this template and at an item (or prototype) it defines
- every {$MACRO} used is defined in the template
- every UserParameter key used by a template exists in userparameters/*.conf
Exit 0 when all is fine, 1 otherwise.
"""
import glob
import re
import sys

import yaml

UUID = re.compile(r"^[0-9a-f]{12}4[0-9a-f]{3}[89ab][0-9a-f]{15}$")
MACRO = re.compile(r"\{\$[A-Z0-9_.]+\}")
REF = re.compile(r"/([^/]+)/([^,()]+\[.*?\]|[A-Za-z0-9_.]+)[,)]")

errors = []
seen = {}


def err(f, msg):
    errors.append(f"{f}: {msg}")


def walk_uuids(f, node, path="$"):
    if isinstance(node, dict):
        if "uuid" in node:
            u = node["uuid"]
            if not isinstance(u, str) or not UUID.match(u):
                err(f, f"{path}: bad uuid {u!r} (Zabbix wants UUIDv4, 32 hex, no dashes)")
            elif u in seen:
                err(f, f"{path}: uuid {u} also used in {seen[u]}")
            else:
                seen[u] = f"{f} {path}"
        for k, v in node.items():
            walk_uuids(f, v, f"{path}.{k}")
    elif isinstance(node, list):
        for i, v in enumerate(node):
            walk_uuids(f, v, f"{path}[{i}]")


def userparameter_keys():
    keys = set()
    for conf in glob.glob("userparameters/*.conf"):
        for line in open(conf, encoding="utf-8"):
            m = re.match(r"UserParameter=([^\[,]+)", line.strip())
            if m:
                keys.add(m.group(1))
    return keys


up_keys = userparameter_keys()
files = sorted(glob.glob("templates/*.yaml"))
if not files:
    print("no templates found")
    sys.exit(1)

for f in files:
    doc = yaml.safe_load(open(f, encoding="utf-8"))
    exp = doc.get("zabbix_export") or {}
    if str(exp.get("version")) != "7.0":
        err(f, f"export version {exp.get('version')!r}, expected '7.0'")
    walk_uuids(f, exp)
    for t in exp.get("templates", []):
        name = t["template"]
        defined = {m["macro"] for m in t.get("macros", [])}
        items = {i["key"]: i for i in t.get("items", [])}
        protos = {}
        triggers = []
        for i in items.values():
            triggers += i.get("triggers", [])
        for rule in t.get("discovery_rules", []):
            for p in rule.get("item_prototypes", []):
                protos[p["key"]] = p
                triggers += p.get("trigger_prototypes", [])
            triggers += rule.get("trigger_prototypes", [])
        triggers += t.get("triggers", [])
        all_keys = set(items) | set(protos)

        for tr in triggers:
            refs = REF.findall(tr["expression"])
            if not refs:
                err(f, f"trigger {tr['name']!r}: no item reference in {tr['expression']!r}")
            for tmpl, key in refs:
                if tmpl != name:
                    err(f, f"trigger {tr['name']!r} points at template {tmpl!r}, not {name!r}")
                if key not in all_keys:
                    err(f, f"trigger {tr['name']!r} uses unknown item key {key!r}")

        text = yaml.safe_dump(t)
        for m in sorted(set(MACRO.findall(text)) - defined):
            err(f, f"macro {m} is used but not defined in template {name!r}")

        for key, i in items.items():
            base = key.split("[")[0]
            if i.get("type", "ZABBIX_PASSIVE") in ("ZABBIX_PASSIVE", "ZABBIX_ACTIVE") and base.startswith("pg."):
                if base not in up_keys:
                    err(f, f"item {key!r} needs UserParameter {base!r}, not found in userparameters/")

        print(f"{f}: template {name!r}: {len(items)} items, {len(protos)} prototypes, "
              f"{len(triggers)} triggers, {len(defined)} macros")

if errors:
    print("\n".join(errors))
    sys.exit(1)
print(f"OK: {len(files)} templates, {len(seen)} unique uuids")
