"""Pull verified existing packages. The registry and per-target results stay local."""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HOME = Path.home()
ROOTS = dict(C=".codex", A=".agents", L=".claude", G=".gemini/config")
CONFIG = HOME / ".config/skill-sync"
sys.path.insert(0, str(HOME / ".codex/skills/skill-sync-backup/scripts"))
import sync_all as audit


def check(ok):
    if not ok:
        raise ValueError("verification failed")


def git(*args):
    return subprocess.check_output(
        ["git", *args], stderr=subprocess.PIPE, timeout=180,
        env=dict(os.environ, GIT_TERMINAL_PROMPT="0", GCM_INTERACTIVE="Never")
    ).decode().strip()


def url(repo):
    check(re.fullmatch(r"[a-zA-Z0-9_-][a-zA-Z0-9_.-]*", repo))
    return "https://github.com/prayer168/" + repo + ".git"


def head(repo):
    try:
        result = git("ls-remote", url(repo), "HEAD").split()[0]
        check(re.fullmatch("[a-f0-9]{40}", result))
        return result
    except Exception:
        return None


def identity(path):
    text = (path / "SKILL.md").read_text(encoding="utf-8-sig")
    name = re.search(r"(?m)^name:[ \t]*(.+)$", text)
    check(name)
    file = path / "VERSION"
    field = re.search(r"(?m)^ *version:[ \t]*(.+)$", text)
    version = file.read_text(encoding="utf-8-sig") if file.exists() else field[1] if field else ""
    match = re.search(r"\d+(?:\.\d+)+", version)
    return name[1].strip(), tuple(map(int, match[0].split("."))) if match else ()


def target(item):
    root = HOME / ROOTS[item["platform"]] / "skills"
    path = root / audit.safe(item["name"])
    check(path.resolve() == path and not (path / ".git").exists())
    return path


def atomic_save(path, value):
    tmp = path.with_suffix("." + uuid.uuid4().hex + ".tmp")
    audit.save(tmp, value)
    os.replace(tmp, path)


def install(item, src, dst, revision, dry):
    files = audit.tree(src)
    check(not any(Path(f).name.lower().startswith(".env") and not f.endswith(".example") for f in files))
    source = audit.fingerprint(files)
    if source == item["source"]:
        if not dry:
            item["commit"] = revision
        return "protected" if item["protected"] else "current"
    if item["protected"]:
        return "kept"
    old = audit.tree(dst)
    if audit.fingerprint(old) != item["installed"]:
        return "kept"
    backup = dst.parent.parent / "skill_backups"
    check(backup.resolve() == backup)
    with tempfile.TemporaryDirectory() as temp:
        stage = Path(temp) / "package"
        shutil.copytree(src, stage, ignore=shutil.ignore_patterns(".git", "__pycache__"))
        if item["alias"]:
            if identity(stage)[0].strip("'\"") != item.get("source_name"):
                return "kept"
            f = stage / "SKILL.md"
            f.write_text(re.sub(r"(?m)^name:.*$", "name: " + dst.name,
                                f.read_text(encoding="utf-8-sig"), count=1), encoding="utf8")
        name, version = identity(dst)
        new_name, new_version = identity(stage)
        if name != new_name or new_version < version:
            return "kept"
        new = audit.tree(stage)
        if dry:
            return "pending"
        backup.mkdir(exist_ok=True)
        saved = backup / (dst.name + "-" + uuid.uuid4().hex)
        with tempfile.TemporaryDirectory(dir=backup) as work:
            incoming = Path(work) / "incoming"
            shutil.copytree(stage, incoming)
            check(audit.tree(incoming) == new and target(item) == dst and audit.tree(dst) == old)
            dst.rename(saved)
            try:
                check(audit.tree(saved) == old)
                incoming.rename(dst)
            except Exception:
                saved.rename(dst)
                raise
        item.update(commit=revision, source=source, installed=audit.fingerprint(new))
        return "updated"


def sync(item, revision, temp, dry):
    dst = target(item)
    if not dst.is_dir() or audit.fingerprint(audit.tree(dst)) != item["installed"]:
        return "kept"
    check(revision and re.fullmatch("[a-f0-9]{40}", item["commit"]))
    if revision == item["commit"]:
        return "protected" if item["protected"] else "current"
    repo = item["repo"]
    checkout = temp / repo
    if not checkout.exists():
        git("clone", "--filter=blob:none", "--single-branch", "--quiet", url(repo), str(checkout))
    check(git("-C", checkout, "rev-parse", "HEAD") == revision)
    git("-C", checkout, "merge-base", "--is-ancestor", item["commit"], revision)
    sub = Path(item["sub"])
    check(not sub.anchor and all(part in (".claude", ".codex") or audit.safe(part) for part in sub.parts))
    src = checkout / sub
    check(src.resolve() == src and (src / "SKILL.md").is_file())
    return install(item, src, dst, revision, dry)


def compare_local(items):
    groups = {}
    for item in items:
        if item.get("compare_only"):
            groups.setdefault(item["name"], []).append(item)
    status = {}
    for name, copies in groups.items():
        try:
            hashes = {audit.fingerprint(audit.tree(target(i))) for i in copies}
            status[name] = "compared" if len(hashes) == 1 and len(copies) > 1 else "kept"
        except Exception:
            status[name] = "errors"
    return status


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dry-run", action="store_true")
    dry = parser.parse_args().dry_run
    path = CONFIG / "packages.json"
    items = audit.read(path)
    check(len({target(i) for i in items}) == len(items))
    repos = sorted({i["repo"] for i in items if not i.get("compare_only")})
    local = compare_local(items)
    with ThreadPoolExecutor(5) as pool:
        revisions = dict(zip(repos, pool.map(head, repos)))
    results = {k: [] for k in ("compared", "current", "updated", "protected", "pending", "kept", "errors")}
    with tempfile.TemporaryDirectory() as temp:
        for item in items:
            try:
                if item.get("compare_only"):
                    status = local[item["name"]]
                else:
                    status = sync(item, revisions[item["repo"]], Path(temp), dry)
            except Exception:
                status = "errors"
            results[status].append(item["platform"] + "/" + item["name"])
    if not dry:
        atomic_save(path, items)
        atomic_save(CONFIG / "packages-latest.json", results)
    print(json.dumps({key: len(value) for key, value in results.items()}))
    return int(bool(results["errors"]))


if __name__ == "__main__":
    sys.exit(main())
