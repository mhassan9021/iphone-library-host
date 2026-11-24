#!/usr/bin/env python3
"""Checks a catalog against the rules observed in the LG client (network-library.js, v0.1.113).
Independent re-implementation of those rules. Usage: check_catalog.py URL_OR_FILE [--fetch]
With a URL it also downloads each game fully (one plain GET) and compares byte counts,
like the TV does. Use only against your own local server."""
import json, re, sys, ipaddress, urllib.request
from urllib.parse import urlparse, urljoin
MAX = 512 * 1024 * 1024
EXT = re.compile(r'\.(chd|nes|md|gen|smd|gba|a26)$', re.I)

def private(host):
    try:
        ip = ipaddress.IPv4Address(host)
    except ValueError:
        return False
    return host == '127.0.0.1' or ip in ipaddress.ip_network('10.0.0.0/8') \
        or ip in ipaddress.ip_network('192.168.0.0/16') or ip in ipaddress.ip_network('172.16.0.0/12')

def local(url, base):
    u = urlparse(urljoin(base, url))
    if u.scheme not in ('http', 'https') or not private(u.hostname or '') or u.username or u.password:
        raise ValueError('not a local http address: ' + url)
    return u

def validate(raw, base):
    if raw.get('format') != 'morph-games-library' or raw.get('version') != 1 or not isinstance(raw.get('games'), list) or len(raw['games']) > 10000:
        raise ValueError('not a morph-games-library v1')
    b = local(base, base)
    seen = set()
    for g in raw['games']:
        ok = (isinstance(g.get('id'), str) and 1 <= len(g['id']) <= 256 and g['id'] not in seen
              and isinstance(g.get('name'), str) and len(g['name']) <= 512 and EXT.search(g['name'])
              and isinstance(g.get('size'), int) and 1 <= g['size'] <= MAX and isinstance(g.get('url'), str))
        if not ok: raise ValueError('invalid entry: %r' % g.get('name'))
        seen.add(g['id'])
        for key in ('url', 'cover'):
            if key == 'cover' and not isinstance(g.get('cover'), str): continue
            u = local(g[key], base)
            if (u.scheme, u.netloc) != (b.scheme, b.netloc): raise ValueError('different origin: ' + g[key])
    return raw['games']

def main():
    src = sys.argv[1]
    if src.startswith('http'):
        if not urlparse(src).path.endswith('/catalog.json'): raise SystemExit('address must end in /catalog.json')
        data = urllib.request.urlopen(src, timeout=15).read()
        if len(data) > 2 * 1024 * 1024: raise SystemExit('catalog over 2 MB')
        base = src
    else:
        data = open(src, 'rb').read(); base = 'http://192.168.1.50:8787/tok/catalog.json'
    games = validate(json.loads(data), base)
    print('catalog OK: %d games' % len(games))
    if src.startswith('http') and '--fetch' in sys.argv:
        for g in games:
            body = urllib.request.urlopen(urljoin(base, g['url']), timeout=120)
            n = len(body.read())
            print(('OK ' if n == g['size'] and body.status == 200 else 'BAD ') + g['name'], n, g['size'])

main()
