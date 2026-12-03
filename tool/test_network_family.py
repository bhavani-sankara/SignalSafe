#!/usr/bin/env python3
"""The database's network_family() must agree with the app's data file
(assets/regions.json) on every Indian code, or towers and SIMs would land in
different networks. Reads the latest migration that defines it."""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def latest_sql() -> str:
    found = [
        p for p in sorted((ROOT / 'supabase' / 'migrations').glob('*.sql'))
        if 'function public.network_family' in p.read_text()
    ]
    return found[-1].read_text()


def sql_families(sql: str) -> dict[str, str]:
    out = {}
    for codes, fam in re.findall(r"when op in \(([^)]*)\) then '(\w+)'", sql):
        for c in re.findall(r"'([\d-]+)'", codes):
            if c in out:
                sys.exit(f'{c} is listed twice ({out[c]} and {fam})')
            out[c] = fam
    return out


def main() -> int:
    sql = sql_families(latest_sql())
    data = json.loads((ROOT / 'assets' / 'regions.json').read_text())
    bad = []
    for n in data['countries']['IN']['networks']:
        if n['id'] not in ('jio', 'airtel', 'vi', 'bsnl'):
            continue
        for c in n['codes']:
            if sql.get(c) != n['id']:
                bad.append(f'{c}: app says {n["id"]}, database says {sql.get(c)}')
    if bad:
        print('network_family disagrees with assets/regions.json:')
        print('\n'.join(bad))
        return 1
    print(f'network_family: {len(sql)} codes agree with assets/regions.json')
    return 0


if __name__ == '__main__':
    sys.exit(main())
