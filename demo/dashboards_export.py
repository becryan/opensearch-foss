#!/usr/bin/env python3
"""Exports dashboards from OpenSearch Dashboards back into dashboards/*.ndjson.

Rearrange or rebuild anything in the browser, run this, commit the result.

Each dashboard gets its own file. The export follows the dashboard's references,
so a panel you removed in the UI stops being referenced. By default the
visualisation itself is still kept in the file, because losing it from the repo
because it spent a moment off a dashboard is rarely what you want. Pass --prune
to drop unreferenced objects instead.
"""

import argparse
import base64
import json
import os
import ssl
import sys
import urllib.error
import urllib.request

# dashboard id -> file it lives in
DASHBOARDS = {
    "satellite-metadata-overview": "dashboards/satellite-metadata.ndjson",
    "tile-workflow-overview": "dashboards/tile-workflow.ndjson",
}


def client(url, user, password):
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    opener = urllib.request.build_opener(urllib.request.HTTPSHandler(context=ctx))
    # Sent up front rather than via HTTPBasicAuthHandler: Dashboards answers an
    # unauthenticated request with a plain 401 and no WWW-Authenticate header,
    # so there is no challenge for the handler to respond to.
    token = base64.b64encode(f"{user}:{password}".encode()).decode()
    opener.addheaders = [("Authorization", f"Basic {token}")]
    return opener


def post(opener, url, path, body, tenant=None):
    req = urllib.request.Request(f"{url}{path}",
                                 data=json.dumps(body).encode(), method="POST")
    req.add_header("Content-Type", "application/json")
    req.add_header("osd-xsrf", "true")
    if tenant:
        req.add_header("securitytenant", tenant)
    try:
        with opener.open(req, timeout=120) as r:
            return r.read().decode()
    except urllib.error.HTTPError as e:
        raise SystemExit(f"POST {path} -> HTTP {e.code}\n"
                         f"{e.read().decode(errors='replace')[:600]}")
    except urllib.error.URLError as e:
        raise SystemExit(f"Cannot reach Dashboards at {url}: {e.reason}")


def parse_ndjson(text):
    """Returns (objects, summary_line_or_None)."""
    objs, summary = [], None
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        o = json.loads(line)
        if "type" in o and "id" in o:
            objs.append(o)
        else:
            summary = o
    return objs, summary


def load_existing(path):
    if not os.path.exists(path):
        return []
    with open(path) as f:
        return parse_ndjson(f.read())[0]


def export_objects(opener, url, tenant, objects):
    return post(opener, url, "/api/saved_objects/_export",
                {"objects": objects, "includeReferencesDeep": True}, tenant)


def main(argv):
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("dashboards", nargs="*", default=[],
                   help="dashboard ids to export (default: all known ones)")
    p.add_argument("--url", default=os.environ.get("DASHBOARDS_URL",
                                                   "http://localhost:5601"))
    p.add_argument("--user", default="admin")
    p.add_argument("--tenant", default=os.environ.get("TENANT") or None)
    p.add_argument("--prune", action="store_true",
                   help="drop objects the dashboard no longer references")
    args = p.parse_args(argv)

    pw = os.environ.get("OPENSEARCH_INITIAL_ADMIN_PASSWORD")
    if not pw:
        raise SystemExit("OPENSEARCH_INITIAL_ADMIN_PASSWORD is not set")

    wanted = args.dashboards or list(DASHBOARDS)
    opener = client(args.url, args.user, pw)

    for did in wanted:
        path = DASHBOARDS.get(did)
        if not path:
            print(f"! unknown dashboard id '{did}'. Known: {', '.join(DASHBOARDS)}")
            continue

        text = export_objects(opener, args.url, args.tenant,
                              [{"type": "dashboard", "id": did}])
        if text.lstrip().startswith('{"statusCode"'):
            print(f"! export of {did} failed: {text[:300]}")
            continue

        objs, _ = parse_ndjson(text)
        new_ids = {(o["type"], o["id"]) for o in objs}

        # Anything the committed file had that the dashboard no longer
        # references. Re-exported so it stays in the repo, unless --prune.
        orphans = [o for o in load_existing(path)
                   if (o["type"], o["id"]) not in new_ids]
        kept = []
        if orphans and not args.prune:
            extra = export_objects(
                opener, args.url, args.tenant,
                [{"type": o["type"], "id": o["id"]} for o in orphans])
            if not extra.lstrip().startswith('{"statusCode"'):
                for o in parse_ndjson(extra)[0]:
                    if (o["type"], o["id"]) not in new_ids:
                        new_ids.add((o["type"], o["id"]))
                        kept.append(o)

        final = objs + kept
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            for o in final:
                f.write(json.dumps(o, separators=(",", ":")) + "\n")
            f.write(json.dumps({"exportedCount": len(final), "missingRefCount": 0,
                                "missingReferences": []},
                               separators=(",", ":")) + "\n")

        panels = 0
        for o in objs:
            if o["type"] == "dashboard":
                panels = len(json.loads(o["attributes"]["panelsJSON"]))
        print(f"{path}")
        print(f"    dashboard   : {did}  ({panels} panels)")
        print(f"    on dashboard: {len(objs) - 1} referenced objects")
        if kept:
            print(f"    kept off-dashboard: "
                  f"{', '.join(o['id'] for o in kept)}")
        if orphans and args.prune:
            print(f"    pruned: {', '.join(o['id'] for o in orphans)}")

    print("\nCommit the files to keep the dashboards with the repo.")


if __name__ == "__main__":
    main(sys.argv[1:])
