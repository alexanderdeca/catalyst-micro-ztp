#!/usr/bin/env python3
"""Render one config per switch: switches.csv + sites.yml -> out/<SERIAL>.cfg

    pip install jinja2 pyyaml
    cp secrets.example.yml secrets.yml      # then edit
    ./render.py                             # writes out/
    ./render.py --secrets secrets.example.yml --allow-placeholders

The sheet has four columns: serial, site, uplink switch, uplink port.
Hostname, management address and VLANs are worked out from the site.
"""
import argparse
import csv
import ipaddress
import sys
from pathlib import Path

import yaml
from jinja2 import Environment, FileSystemLoader, StrictUndefined

HERE = Path(__file__).resolve().parent


def load_rows(path):
    with open(path, newline="") as f:
        rows = [r for r in csv.DictReader(f) if r.get("serial", "").strip()]
    seen = set()
    for r in rows:
        if r["serial"] in seen:
            sys.exit(f"{path}: serial {r['serial']} is in the sheet twice")
        seen.add(r["serial"])
    return rows


def load_secrets(path, allow_placeholders):
    try:
        secrets = yaml.safe_load(Path(path).read_text()) or {}
    except FileNotFoundError:
        sys.exit(f"{path} not found (copy secrets.example.yml and fill it in)")
    for key in ("enable", "user", "password"):
        if not secrets.get(key):
            sys.exit(f"{path}: '{key}' is missing")
        if secrets[key] == "CHANGE-ME" and not allow_placeholders:
            sys.exit(f"{path}: '{key}' is still CHANGE-ME")
    return secrets


def build(row, seq, site, secrets):
    """Everything the template needs for one switch."""
    net = ipaddress.ip_network(site["mgmt_net"])
    # Addresses go out in sheet order. Only ever append rows to the sheet:
    # insert one in the middle and every switch below it moves. (NetBox
    # does this properly, it remembers who got which address.)
    ip = net.network_address + site["first_host"] + seq
    if ip not in net or ip == net.broadcast_address:
        sys.exit(f"{row['serial']}: no address left in {net}")
    o = str(ip).split(".")

    stack = site["stacks"].get(row["uplink_switch"])
    if stack is None:
        sys.exit(f"{row['serial']}: uplink switch {row['uplink_switch']} "
                 f"is not a stack of site {row['site']}")

    # only the VLANs this switch uses, not the whole site
    wanted = {site["mgmt_vlan"], stack["data"], stack["voice"], site["blackhole_vlan"]}
    vlans = sorted((vid, name) for vid, name in site["vlans"].items() if vid in wanted)
    if len(vlans) != len(wanted):
        sys.exit(f"{row['serial']}: a VLAN of {row['uplink_switch']} has no name in sites.yml")

    return {
        "serial": row["serial"],
        "site": row["site"],
        "hostname": f"{site['name_prefix']}-{o[1]}-{o[2]}-{o[3]}",
        "mgmt_ip": str(ip),
        "mgmt_mask": str(net.netmask),
        "mgmt_vlan": site["mgmt_vlan"],
        "gateway": site["gateway"],
        "domain": site["domain"],
        "ntp": site["ntp"],
        "syslog": site["syslog"],
        "blackhole_vlan": site["blackhole_vlan"],
        "data_vlan": stack["data"],
        "voice_vlan": stack["voice"],
        "vlans": vlans,
        "uplink_switch": row["uplink_switch"],
        "uplink_port": row["uplink_port"],
        "secrets": secrets,
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--sheet", default=HERE / "switches.csv")
    ap.add_argument("--sites", default=HERE / "sites.yml")
    ap.add_argument("--secrets", default=HERE / "secrets.yml")
    ap.add_argument("--out", default=HERE / "out")
    ap.add_argument("--allow-placeholders", action="store_true",
                    help="render with CHANGE-ME secrets (for the examples only)")
    args = ap.parse_args()

    sites = yaml.safe_load(Path(args.sites).read_text())
    secrets = load_secrets(args.secrets, args.allow_placeholders)
    # StrictUndefined: a typo in the template is an error, not an empty string
    env = Environment(loader=FileSystemLoader(HERE), undefined=StrictUndefined,
                      trim_blocks=True, lstrip_blocks=True, keep_trailing_newline=True)
    template = env.get_template("micro.j2")

    out = Path(args.out)
    out.mkdir(exist_ok=True)
    per_site = {}
    print(f"{'serial':<13} {'hostname':<17} {'mgmt ip':<13} uplink")
    for row in load_rows(args.sheet):
        row = {k: v.strip() for k, v in row.items()}
        site = sites.get(row["site"])
        if site is None:
            sys.exit(f"{row['serial']}: site {row['site']} is not in {args.sites}")
        seq = per_site.get(row["site"], 0)
        per_site[row["site"]] = seq + 1
        ctx = build(row, seq, site, secrets)
        (out / f"{row['serial']}.cfg").write_text(template.render(ctx))
        print(f"{ctx['serial']:<13} {ctx['hostname']:<17} {ctx['mgmt_ip']:<13} "
              f"{ctx['uplink_switch']} {ctx['uplink_port']}")
    print(f"\n{sum(per_site.values())} config(s) in {out}/")


if __name__ == "__main__":
    main()
