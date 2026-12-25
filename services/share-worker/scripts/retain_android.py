"""Retain the live and previous Android builds on R2. Preview unless --apply."""
import argparse
import json
import os
import re
import subprocess
import sys
from urllib.parse import urlencode
from urllib.request import Request, urlopen

CHANNELS = {
    "download": ("dshgo-dl", "update.json"),
    "beta": ("dshgo-share", "beta/update.json"),
    "run": ("dshgo-dl", "run/update.json"),
}


def github_assets():
    lines = subprocess.check_output([
        "gh", "api", "--paginate", "repos/ccch1mneyyy/dsh-Go/releases?per_page=100",
        "--jq", ".[] | select(.draft == false) | {tag_name, assets: [.assets[] | {name,size,digest}]}",
    ])
    return {(release["tag_name"], a["name"]): (a["size"], a["digest"])
            for release in map(json.loads, lines.splitlines()) for a in release["assets"]}


def inventory(request, channel):
    params = {"prefix": channel + "/", "per_page": 1000}
    items = {}
    while True:
        page = json.loads(request("?" + urlencode(params)))
        if not page["success"]:
            raise ValueError("R2 listing failed")
        items.update((o["key"], o) for o in page["result"])
        info = page.get("result_info") or {}
        if not info.get("is_truncated"):
            return items
        params["cursor"] = info["cursor"]


def version_order(version):
    return tuple(map(int, re.findall(r"[0-9]+", version)))


def candidates(channel, live, items):
    product = "dsh-run" if channel == "run" else "dsh-go"
    ver = r"[0-9]+\.[0-9]+\.[0-9]+" + (r"-run\.[0-9]+" if channel == "run" else "")
    current = live["version"].split("+")[0]
    if not re.fullmatch(ver, current):
        return {}
    arm = live["assets"]["arm64"]
    if arm["name"] != f"{product}-{current}-arm64.apk":
        raise ValueError("unexpected live APK")
    for asset in [arm, *live.get("patches", {}).get("arm64", [])]:
        key = f"{channel}/{current}/{asset['name']}"
        if items[key]["size"] != asset["size"]:
            raise ValueError("incomplete live release")

    pattern = re.compile(rf"{channel}/({ver})/{product}-\1(?:-arm64\.apk|-from-{ver}-arm64\.dshdelta)")
    older = {}
    for key in items:
        match = pattern.fullmatch(key)
        if match and version_order(match[1]) < version_order(current):
            older.setdefault(match[1], []).append(key)
    # A partially removed version with only patches cannot serve as rollback.
    apks = [v for v, keys in older.items() if any(k.endswith(".apk") for k in keys)]
    if not apks:
        return {}
    previous = version_order(max(apks, key=version_order))
    return {v: keys for v, keys in older.items() if version_order(v) < previous}


def archived(request, channel, groups, items, archives):
    for version, keys in groups.items():
        sums = f"{channel}/{version}/SHA256SUMS"
        if sums not in items:
            continue
        hashes = {}
        for line in request("/" + sums).decode().splitlines():
            digest, name = line.split()
            if name in hashes or not re.fullmatch("[0-9a-f]{64}", digest):
                raise ValueError("invalid SHA256SUMS")
            hashes[name] = "sha256:" + digest
        for key in keys:
            name = key.split("/")[-1]
            if name in hashes and archives.get(("v" + version, name)) == (items[key]["size"], hashes[name]):
                yield key


def retain(request, channel, expected, archives, apply=False):
    manifest = "/" + CHANNELS[channel][1]
    original = request(manifest)
    live = json.loads(original)
    if live["version"] != expected:
        raise ValueError("live version changed")
    items = inventory(request, channel)
    groups = candidates(channel, live, items)
    keys = list(archived(request, channel, groups, items, archives))
    skipped = sum(map(len, groups.values())) - len(keys)
    print(f"{channel}: {len(keys)} archived objects, {skipped} unverified (kept)")
    if not apply or not keys:
        return keys
    latest = inventory(request, channel)
    if request(manifest) != original or any(latest[k]["etag"] != o["etag"] for k, o in items.items()):
        raise ValueError("release contents changed")
    for key in keys:
        request("/" + key, "DELETE")
        print("removed", key)
    return keys


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("channel", choices=CHANNELS)
    parser.add_argument("version")
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    bucket, _ = CHANNELS[args.channel]
    url = f"https://api.cloudflare.com/client/v4/accounts/{os.environ['CF_ACCOUNT_ID']}/r2/buckets/{bucket}/objects"
    auth = {"Authorization": "Bearer " + sys.stdin.read().strip()}

    def request(path, method="GET"):
        with urlopen(Request(url + path, headers=auth, method=method), timeout=30) as response:
            return response.read()

    keys = retain(request, args.channel, args.version, github_assets(), args.apply)
    if not args.apply:
        for key in keys:
            print("would remove", key)


if __name__ == "__main__":
    main()
