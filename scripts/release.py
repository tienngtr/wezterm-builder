#!/usr/bin/env python3
"""Release planning and assembly.

  release.py plan      -> computes what to build and the version numbers,
                          writes key=value lines to $GITHUB_OUTPUT
  release.py assemble  -> merges freshly built platforms with the assets reused
                          from the base (latest) release into one complete,
                          self-describing release directory

Versioning model
  upstream version   wezterm's own YYYYMMDD-HHMMSS-hash of the pinned commit
  revision (per platform)  packaging revision; starts at 1 for every new
                     upstream commit and is bumped only for that platform when
                     it is rebuilt
  release tag        <upstream version>-arch<A>-ubuntu<U>; every release holds
                     the complete current set for all platforms, so "latest"
                     is always the place to look.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

PLATFORMS = ("arch", "ubuntu")
REPO_ROOT = Path(__file__).resolve().parent.parent


def sh(*args, **kw):
    return subprocess.run(args, check=True, text=True, capture_output=True, **kw).stdout.strip()


def retry(fn, attempts=4):
    import time
    for i in range(attempts):
        try:
            return fn()
        except subprocess.CalledProcessError as e:
            if i == attempts - 1:
                raise
            print(f"retrying after error: {e.stderr}", file=sys.stderr)
            time.sleep(10 * (i + 1))


def latest_release():
    """Return (tag, manifest) of the latest published release, or (None, None)."""
    try:
        tag = retry(lambda: sh("gh", "release", "view", "--json", "tagName", "--jq", ".tagName"))
    except subprocess.CalledProcessError as e:
        if "release not found" in e.stderr:
            return None, None
        raise
    with tempfile.TemporaryDirectory() as d:
        retry(lambda: sh("gh", "release", "download", tag, "-p", "manifest.json", "-D", d))
        return tag, json.loads(Path(d, "manifest.json").read_text())


def env_file():
    vals = {}
    for line in (REPO_ROOT / "upstream.env").read_text().splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            k, v = line.split("=", 1)
            vals[k.strip()] = v.strip()
    return vals


def resolve_ref(repo, ref):
    if re.fullmatch(r"[0-9a-f]{40}", ref):
        return ref
    out = retry(lambda: sh("git", "ls-remote", repo, ref, f"refs/tags/{ref}^{{}}"))
    lines = [l.split() for l in out.splitlines() if l]
    if not lines:
        sys.exit(f"cannot resolve upstream ref {ref!r}; use a branch, tag or full SHA")
    peeled = [sha for sha, name in lines if name.endswith("^{}")]
    return peeled[0] if peeled else lines[0][0]


def upstream_version(repo, commit):
    with tempfile.TemporaryDirectory() as d:
        sh("git", "init", "-q", d)
        retry(lambda: sh("git", "-C", d, "fetch", "-q", "--depth", "1", "--filter=blob:none", repo, commit))
        return sh("git", "-C", d, "-c", "core.abbrev=8", "show", "-s", "--format=%cd-%h",
                  "--date=format:%Y%m%d-%H%M%S", "FETCH_HEAD")


def plan():
    platforms = os.environ.get("PLATFORMS", "all")
    ref = os.environ.get("UPSTREAM_REF", "").strip()
    pin = env_file()
    repo = pin["UPSTREAM_REPO"]
    base_tag, base = latest_release()

    if platforms == "all":
        build = set(PLATFORMS)
        commit = resolve_ref(repo, ref) if ref else pin["UPSTREAM_COMMIT"]
    else:
        if platforms not in PLATFORMS:
            sys.exit(f"unknown platform selection {platforms}")
        if base is None:
            sys.exit("a platform-only rebuild needs an existing release; run a full release first")
        if ref:
            sys.exit("upstream_ref can only be changed by a full (all platforms) release")
        build = {platforms}
        commit = base["upstream"]["commit"]  # never advanced by partial rebuilds

    same_upstream = base is not None and base["upstream"]["commit"] == commit
    revs = {}
    for p in PLATFORMS:
        if p in build:
            revs[p] = base["platforms"][p]["revision"] + 1 if same_upstream else 1
        else:
            revs[p] = base["platforms"][p]["revision"]

    version = upstream_version(repo, commit)
    tag = f"{version}-arch{revs['arch']}-ubuntu{revs['ubuntu']}"
    out = {
        "upstream_commit": commit,
        "upstream_version": version,
        "pkgver": version.replace("-", "."),
        "arch_rev": revs["arch"],
        "ubuntu_rev": revs["ubuntu"],
        "build_arch": str("arch" in build).lower(),
        "build_ubuntu": str("ubuntu" in build).lower(),
        "tag": tag,
        "base_tag": base_tag or "",
        "pin_changed": str(commit != pin["UPSTREAM_COMMIT"]).lower(),
    }
    print(json.dumps(out, indent=2))
    with open(os.environ.get("GITHUB_OUTPUT", "/dev/stdout"), "a") as f:
        for k, v in out.items():
            f.write(f"{k}={v}\n")


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def assemble():
    """assemble <built-dir> <out-dir>: built-dir/pkg-<platform>/ holds new builds."""
    built, out = Path(sys.argv[2]), Path(sys.argv[3])
    out.mkdir(parents=True, exist_ok=True)
    tag = os.environ["TAG"]
    base_tag, base = latest_release() if os.environ.get("BASE_TAG") else (None, None)
    if base_tag and base_tag != os.environ["BASE_TAG"]:
        sys.exit(f"latest release changed during the run ({os.environ['BASE_TAG']} -> {base_tag}); re-run")

    manifest = {
        "schema": 1,
        "release": tag,
        "reason": os.environ.get("REASON", ""),
        "workflow_run": f"{os.environ.get('GITHUB_SERVER_URL')}/{os.environ.get('GITHUB_REPOSITORY')}"
                        f"/actions/runs/{os.environ.get('GITHUB_RUN_ID')}",
        "packaging_commit": os.environ.get("GITHUB_SHA", ""),
        "upstream": {
            "repo": env_file()["UPSTREAM_REPO"],
            "commit": os.environ["UPSTREAM_COMMIT"],
            "version": os.environ["UPSTREAM_VERSION"],
        },
        "platforms": {},
    }
    for p in PLATFORMS:
        # download-artifact flattens a single artifact into the target dir, so
        # locate each platform's build by its buildinfo file.
        found = sorted(built.rglob(f"buildinfo-{p}.json"))
        planned = os.environ.get(f"BUILD_{p.upper()}") == "true"
        if planned and not found:
            sys.exit(f"{p} was rebuilt but its artifacts are missing")
        if found:
            info = json.loads(found[0].read_text())
            want = int(os.environ.get(f"{p.upper()}_REV", info["revision"]))
            if info["revision"] != want:
                sys.exit(f"{p}: built revision {info['revision']} != planned {want}")
            src = found[0].parent
            others = [q for q in PLATFORMS if q != p and (src / f"buildinfo-{q}.json").exists()]
            if others:
                sys.exit(f"artifacts of {p} and {others} are mixed in {src}")
            files = sorted(f for f in src.iterdir() if f.is_file())
            for f in files:
                os.replace(f, out / f.name)
            built_in = tag
        else:
            if base is None:
                sys.exit(f"no build and no base release for {p}")
            entry = base["platforms"][p]
            for name in entry["assets"]:
                retry(lambda: sh("gh", "release", "download", base_tag, "-p", name, "-D", str(out), "--clobber"))
            files = [out / n for n in entry["assets"]]
            built_in = entry["built_in_release"]
        info = json.loads((out / f"buildinfo-{p}.json").read_text())
        if info["upstream_commit"] != manifest["upstream"]["commit"]:
            sys.exit(f"{p} assets are for a different upstream commit")
        manifest["platforms"][p] = {
            "revision": info["revision"],
            "package_version": info["package_version"],
            "built_in_release": built_in,
            "build": info,
            "assets": sorted(f.name for f in files),
        }

    (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    sums = [f"{sha256(f)}  {f.name}" for f in sorted(out.iterdir()) if f.name != "SHA256SUMS"]
    (out / "SHA256SUMS").write_text("\n".join(sums) + "\n")
    notes = [f"WezTerm upstream `{manifest['upstream']['version']}` "
             f"([{manifest['upstream']['commit'][:12]}](https://github.com/wezterm/wezterm/commit/{manifest['upstream']['commit']}))",
             "", "| Platform | Package revision | Built in | Assets |", "|---|---|---|---|"]
    for p, e in manifest["platforms"].items():
        notes.append(f"| {p} | {e['revision']} | {e['built_in_release']} | {', '.join('`'+a+'`' for a in e['assets'] if not a.endswith('.json'))} |")
    if manifest["reason"]:
        notes += ["", f"Reason: {manifest['reason']}"]
    notes += ["", "All assets were validated together (native, rootless and AppImage installs, headless, "
              "GUI smoke, SSH multiplexing end-to-end tests including automatic server deployment "
              "with `wezterm-remote`) before publishing. See `manifest.json` for provenance "
              "and `SHA256SUMS` for checksums.",
              "", "Install instructions: see the repository README."]
    (out.parent / "notes.md").write_text("\n".join(notes) + "\n")
    print((out / "manifest.json").read_text())


if __name__ == "__main__":
    {"plan": plan, "assemble": assemble}[sys.argv[1]]()
