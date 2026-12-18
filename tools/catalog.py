#!/usr/bin/env python3
"""Programs catalog (lxios/LxTerm/programs.json): official Linux arm64 builds of popular
programs, each pinned to a version, a download URL on the project's own site or GitHub
release and the file's SHA-256, for the app's Programs screen, which downloads them on
iOS and puts them into a distribution unchanged.

Each recipe is resolved to its newest release, downloaded, checked against the project's
own checksum where it publishes one, unpacked, and its programs run with --version under
lxrun in the Debian root (glibc builds) and the Alpine root (musl or static builds); only
what passes goes into the catalog.

usage: python3 tools/catalog.py DEBIAN_ROOT ALPINE_ROOT OUT.json   (lxrun: build/lxrun)
env: GITHUB_TOKEN (GitHub API, optional)
"""
import hashlib, io, json, os, re, shutil, subprocess, sys, tarfile, tempfile, urllib.request, zipfile

UA = {"User-Agent": "pocketdistro-catalog"}
TOKEN = os.environ.get("GITHUB_TOKEN")
LXRUN = os.path.abspath("build/lxrun")


def get(url, headers=None):
    h = dict(UA)
    if headers: h.update(headers)
    if TOKEN and "api.github.com" in url: h["Authorization"] = "Bearer " + TOKEN
    with urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=120) as r:
        return r.read()


def gh_latest(repo):
    return json.loads(get(f"https://api.github.com/repos/{repo}/releases/latest"))


def gh_asset(rel, pattern):
    for a in rel["assets"]:
        if re.fullmatch(pattern, a["name"]):
            return a["name"], a["browser_download_url"]
    return None


def gh_sums(rel):
    """Checksums the release publishes (checksums.txt, SHA256SUMS, *.sha256): name -> sha256."""
    sums = {}
    for a in rel["assets"]:
        n = a["name"].lower()
        if n.endswith((".sha256", ".sha256sum")) or re.search(r"(checksums|sha256sums|sha2-256sums|shasums).*\.txt$|^sha256sums$|sha256sum\.txt$|_sha256sums$", n):
            try: text = get(a["browser_download_url"]).decode("utf-8", "replace")
            except Exception: continue
            for line in text.splitlines():
                m = re.match(r"\s*([0-9a-f]{64})\s+\*?(\S+)", line)
                if m: sums[os.path.basename(m.group(2))] = m.group(1)
                elif n.endswith((".sha256", ".sha256sum")) and re.fullmatch(r"\s*[0-9a-f]{64}\s*", line):
                    sums[a["name"].rsplit(".sha256", 1)[0]] = line.strip()
    return sums


# rustup-init only installs Rust: Programs runs it once after the download, in a tab (Program.Setup),
# with the C compiler cargo links with from the distribution.
RUSTUP_SETUP = {"command": "H=aarch64-unknown-linux-gnu; [ -e /etc/alpine-release ] && H=aarch64-unknown-linux-musl; rustup-init -y --profile minimal --default-host $H && . \"$HOME/.cargo/env\" && { command -v cc >/dev/null || { command -v apt-get >/dev/null && { ls /var/lib/apt/lists/*_Packages >/dev/null 2>&1 || apt-get update; } && apt-get install -y gcc libc6-dev; } || { command -v dnf >/dev/null && dnf install -y gcc; } || { command -v apk >/dev/null && apk add gcc musl-dev; } || { command -v pacman >/dev/null && pacman -S --noconfirm --needed gcc; } || { command -v zypper >/dev/null && zypper -n install gcc; }; } && cargo --version", "creates": "/root/.cargo/bin/cargo"}

# kind "gh": GitHub release; assets: {"musl"|"glibc"|"any": regex}; bins: program names
# to find in the archive (or the file itself when it is a bare binary, named bins[0]);
# tree: the archive is a directory kept whole in /opt/<id>, its bin/ linked.
R = [
    # AI coding assistants
    dict(id="claude", name="Claude Code", cat="ai", desc="Anthropic's coding agent", home="https://claude.com/claude-code", kind="claude", bins=["claude"], env={"DISABLE_AUTOUPDATER": "1"}),
    dict(id="codex", name="Codex CLI", cat="ai", desc="OpenAI's coding agent", home="https://github.com/openai/codex", kind="gh", repo="openai/codex", assets={"any": r"codex-package-aarch64-unknown-linux-musl\.tar\.gz"}, tree=True, top="", bins=["codex"], rev=1),  # (the full package: the bare binary quits with "no complete local package" when its background server starts)
    dict(id="opencode", name="opencode", cat="ai", desc="Open source coding agent", home="https://opencode.ai", kind="gh", repo="sst/opencode", assets={"glibc": r"opencode-linux-arm64\.(tar\.gz|zip)", "musl": r"opencode-linux-arm64-musl\.(tar\.gz|zip)"}, bins=["opencode"], deps={"musl": dict(libs=["libstdc++.so.6", "libgcc_s.so.1"], apk="libstdc++ libgcc")}),
    # languages and runtimes
    dict(id="node", name="Node.js", cat="lang", desc="JavaScript runtime, LTS", home="https://nodejs.org", kind="node", tree=True, bins=["node", "npm", "npx", "corepack"],
         deps={"glibc": dict(libs=["libatomic.so.1"], apt="libatomic1", dnf="libatomic", zypper="libatomic1", pacman="gcc-libs")},
         rev=1),  # (rev 1: npm and npx from bin/, installs before it get Update)
    dict(id="bun", name="Bun", cat="lang", desc="JavaScript runtime and toolkit", home="https://bun.sh", kind="gh", repo="oven-sh/bun", assets={"glibc": r"bun-linux-aarch64\.zip", "musl": r"bun-linux-aarch64-musl\.zip"}, bins=["bun"], deps={"musl": dict(libs=["libstdc++.so.6", "libgcc_s.so.1"], apk="libstdc++ libgcc")}),
    dict(id="deno", name="Deno", cat="lang", desc="JavaScript and TypeScript runtime", home="https://deno.com", kind="gh", repo="denoland/deno", assets={"glibc": r"deno-aarch64-unknown-linux-gnu\.zip"}, bins=["deno"]),
    dict(id="go", name="Go", cat="lang", desc="The Go toolchain", home="https://go.dev", kind="go", tree=True, bins=["go", "gofmt"], check=["version"]),
    dict(id="rustup", name="rustup", cat="lang", desc="Installs Rust (rustc, cargo)", home="https://rustup.rs", kind="rustup", bins=["rustup-init"], check=["--version"],
         setup=RUSTUP_SETUP, rev=1),  # (rev 1: installs from before the setup step get Update)
    dict(id="uv", name="uv", cat="lang", desc="Python packages and versions, fast", home="https://docs.astral.sh/uv", kind="gh", repo="astral-sh/uv", assets={"any": r"uv-aarch64-unknown-linux-musl\.tar\.gz"}, bins=["uv", "uvx"]),
    dict(id="pnpm", name="pnpm", cat="lang", desc="JavaScript package manager", home="https://pnpm.io", kind="gh", repo="pnpm/pnpm", assets={"glibc": r"pnpm-linux-arm64", "musl": r"pnpm-linuxstatic-arm64"}, bins=["pnpm"]),
    # developer tools
    dict(id="gh", name="GitHub CLI", cat="dev", desc="GitHub from the terminal", home="https://cli.github.com", kind="gh", repo="cli/cli", assets={"any": r"gh_[\d.]+_linux_arm64\.tar\.gz"}, bins=["gh"]),
    dict(id="lazygit", name="lazygit", cat="dev", desc="Git in a terminal UI", home="https://github.com/jesseduffield/lazygit", kind="gh", repo="jesseduffield/lazygit", assets={"any": r"lazygit_[\d.]+_[Ll]inux_arm64\.tar\.gz"}, bins=["lazygit"]),
    dict(id="ruff", name="Ruff", cat="dev", desc="Python linter and formatter", home="https://docs.astral.sh/ruff", kind="gh", repo="astral-sh/ruff", assets={"any": r"ruff-aarch64-unknown-linux-musl\.tar\.gz"}, bins=["ruff"]),
    dict(id="shellcheck", name="ShellCheck", cat="dev", desc="Finds bugs in shell scripts", home="https://www.shellcheck.net", kind="gh", repo="koalaman/shellcheck", assets={"any": r"shellcheck-v[\d.]+\.linux\.aarch64\.tar\.gz"}, bins=["shellcheck"]),
    dict(id="hugo", name="Hugo", cat="dev", desc="Static site generator", home="https://gohugo.io", kind="gh", repo="gohugoio/hugo", assets={"any": r"hugo_[\d.]+_linux-arm64\.tar\.gz"}, bins=["hugo"], check=["version"]),
    dict(id="caddy", name="Caddy", cat="dev", desc="Web server with automatic HTTPS", home="https://caddyserver.com", kind="gh", repo="caddyserver/caddy", assets={"any": r"caddy_[\d.]+_linux_arm64\.tar\.gz"}, bins=["caddy"], check=["version"]),
    dict(id="duckdb", name="DuckDB", cat="dev", desc="SQL database for analytics", home="https://duckdb.org", kind="gh", repo="duckdb/duckdb", assets={"glibc": r"duckdb_cli-linux-arm64\.zip"}, bins=["duckdb"]),
    dict(id="sqlite3", name="SQLite", cat="dev", desc="SQL database in a file", home="https://sqlite.org", kind="gh", repo="sqlite/sqlite", assets={}, bins=["sqlite3"], skip=True),
    dict(id="kubectl", name="kubectl", cat="dev", desc="Kubernetes from the terminal", home="https://kubernetes.io", kind="kubectl", bins=["kubectl"], check=["version", "--client"]),
    dict(id="terraform", name="Terraform", cat="dev", desc="Infrastructure as code", home="https://www.terraform.io", kind="hashicorp", product="terraform", bins=["terraform"]),
    dict(id="just", name="just", cat="dev", desc="Command runner", home="https://just.systems", kind="gh", repo="casey/just", assets={"any": r"just-[\d.]+-aarch64-unknown-linux-musl\.tar\.gz"}, bins=["just"]),
    dict(id="hyperfine", name="hyperfine", cat="dev", desc="Command benchmarks", home="https://github.com/sharkdp/hyperfine", kind="gh", repo="sharkdp/hyperfine", assets={"any": r"hyperfine-v[\d.]+-aarch64-unknown-linux-musl\.tar\.gz"}, bins=["hyperfine"]),
    # terminal tools
    dict(id="ripgrep", name="ripgrep", cat="cli", desc="Fast search in files (rg)", home="https://github.com/BurntSushi/ripgrep", kind="gh", repo="BurntSushi/ripgrep", assets={"glibc": r"ripgrep-[\d.]+-aarch64-unknown-linux-gnu\.tar\.gz"}, bins=["rg"]),
    dict(id="fd", name="fd", cat="cli", desc="Fast, friendly find", home="https://github.com/sharkdp/fd", kind="gh", repo="sharkdp/fd", assets={"any": r"fd-v[\d.]+-aarch64-unknown-linux-musl\.tar\.gz"}, bins=["fd"]),
    dict(id="bat", name="bat", cat="cli", desc="cat with colours", home="https://github.com/sharkdp/bat", kind="gh", repo="sharkdp/bat", assets={"any": r"bat-v[\d.]+-aarch64-unknown-linux-musl\.tar\.gz"}, bins=["bat"]),
    dict(id="fzf", name="fzf", cat="cli", desc="Fuzzy finder", home="https://github.com/junegunn/fzf", kind="gh", repo="junegunn/fzf", assets={"any": r"fzf-[\d.]+-linux_arm64\.tar\.gz"}, bins=["fzf"]),
    dict(id="jq", name="jq", cat="cli", desc="JSON processor", home="https://jqlang.org", kind="gh", repo="jqlang/jq", assets={"any": r"jq-linux-arm64"}, bins=["jq"]),
    dict(id="yq", name="yq", cat="cli", desc="YAML processor", home="https://github.com/mikefarah/yq", kind="gh", repo="mikefarah/yq", assets={"any": r"yq_linux_arm64"}, bins=["yq"]),
    dict(id="eza", name="eza", cat="cli", desc="A modern ls", home="https://eza.rocks", kind="gh", repo="eza-community/eza", assets={"glibc": r"eza_aarch64-unknown-linux-gnu\.tar\.gz"}, bins=["eza"]),
    dict(id="zoxide", name="zoxide", cat="cli", desc="Smarter cd", home="https://github.com/ajeetdsouza/zoxide", kind="gh", repo="ajeetdsouza/zoxide", assets={"any": r"zoxide-[\d.]+-aarch64-unknown-linux-musl\.tar\.gz"}, bins=["zoxide"]),
    dict(id="starship", name="Starship", cat="cli", desc="Shell prompt", home="https://starship.rs", kind="gh", repo="starship/starship", assets={"any": r"starship-aarch64-unknown-linux-musl\.tar\.gz"}, bins=["starship"]),
    dict(id="btop", name="btop", cat="cli", desc="Resource monitor", home="https://github.com/aristocratos/btop", kind="gh", repo="aristocratos/btop", assets={"any": r"btop-aarch64-(unknown-)?linux-musl\.tbz"}, bins=["btop"], skip=True),
    dict(id="glow", name="Glow", cat="cli", desc="Markdown in the terminal", home="https://github.com/charmbracelet/glow", kind="gh", repo="charmbracelet/glow", assets={"any": r"glow_[\d.]+_Linux_arm64\.tar\.gz"}, bins=["glow"]),
    dict(id="yt-dlp", name="yt-dlp", cat="cli", desc="Video and audio downloader", home="https://github.com/yt-dlp/yt-dlp", kind="gh", repo="yt-dlp/yt-dlp", assets={"glibc": r"yt-dlp_linux_aarch64"}, bins=["yt-dlp"]),
    dict(id="rclone", name="rclone", cat="cli", desc="Files to and from cloud storage", home="https://rclone.org", kind="gh", repo="rclone/rclone", assets={"any": r"rclone-v[\d.]+-linux-arm64\.zip"}, bins=["rclone"]),
    dict(id="restic", name="restic", cat="cli", desc="Backups", home="https://restic.net", kind="gh", repo="restic/restic", assets={"any": r"restic_[\d.]+_linux_arm64\.bz2"}, bins=["restic"], skip=True),
    # editors and terminal
    dict(id="nvim", name="Neovim", cat="edit", desc="Vim-based editor", home="https://neovim.io", kind="gh", repo="neovim/neovim", assets={"glibc": r"nvim-linux-arm64\.tar\.gz"}, tree=True, bins=["nvim"]),
    dict(id="helix", name="Helix", cat="edit", desc="Modal editor", home="https://helix-editor.com", kind="gh", repo="helix-editor/helix", assets={"glibc": r"helix-[\d.]+-aarch64-linux\.tar\.xz"}, bins=["hx"], skip=True),
    dict(id="micro", name="micro", cat="edit", desc="Easy terminal editor", home="https://micro-editor.github.io", kind="gh", repo="zyedidia/micro", assets={"any": r"micro-[\d.]+-linux-arm64\.tar\.gz"}, bins=["micro"]),
    dict(experimental=True, id="zellij", name="Zellij", cat="edit", desc="Terminal workspace", home="https://zellij.dev", kind="gh", repo="zellij-org/zellij", assets={"any": r"zellij-aarch64-unknown-linux-musl\.tar\.gz"}, bins=["zellij"]),
]


def resolve(r):
    """-> [(libc, version, url, filename, upstream_sha256 or None)]"""
    k = r["kind"]
    if k == "gh":
        rel = gh_latest(r["repo"])
        sums = gh_sums(rel)
        out = []
        for libc, pat in r["assets"].items():
            a = gh_asset(rel, pat)
            if a: out.append((libc, re.sub(r"^[^\d]*", "", rel["tag_name"]) or rel["tag_name"], a[1], a[0], sums.get(a[0])))
        return out
    if k == "claude":
        base = "https://downloads.claude.ai/claude-code-releases"
        v = get(base + "/latest").decode().strip()
        man = json.loads(get(f"{base}/{v}/manifest.json"))
        out = []
        for libc, plat in (("glibc", "linux-arm64"), ("musl", "linux-arm64-musl")):
            p = man.get("platforms", {}).get(plat)
            if p: out.append((libc, v, f"{base}/{v}/{plat}/claude", "claude", p.get("checksum")))
        return out
    if k == "node":
        idx = json.loads(get("https://nodejs.org/dist/index.json"))
        v = next(x["version"] for x in idx if x["lts"])
        name = f"node-{v}-linux-arm64.tar.gz"
        sums = get(f"https://nodejs.org/dist/{v}/SHASUMS256.txt").decode()
        sha = next((l.split()[0] for l in sums.splitlines() if l.endswith(" " + name)), None)
        return [("glibc", v.lstrip("v"), f"https://nodejs.org/dist/{v}/{name}", name, sha)]
    if k == "go":
        rel = json.loads(get("https://go.dev/dl/?mode=json"))[0]
        f = next(x for x in rel["files"] if x["os"] == "linux" and x["arch"] == "arm64" and x["kind"] == "archive")
        return [("any", rel["version"].lstrip("go"), "https://go.dev/dl/" + f["filename"], f["filename"], f["sha256"])]
    if k == "rustup":
        # a versioned URL: dist/ always serves the newest, so a pinned checksum breaks at its next release
        v = re.search(r"version = '([^']+)'", get("https://static.rust-lang.org/rustup/release-stable.toml").decode()).group(1)
        u = f"https://static.rust-lang.org/rustup/archive/{v}/aarch64-unknown-linux-musl/rustup-init"
        sha = get(u + ".sha256").decode().split()[0]
        return [("any", v, u, "rustup-init", sha)]
    if k == "kubectl":
        v = get("https://dl.k8s.io/release/stable.txt").decode().strip()
        u = f"https://dl.k8s.io/release/{v}/bin/linux/arm64/kubectl"
        return [("any", v.lstrip("v"), u, "kubectl", get(u + ".sha256").decode().split()[0])]
    if k == "hashicorp":
        idx = json.loads(get(f"https://api.releases.hashicorp.com/v1/releases/{r['product']}?limit=5"))
        rel = next(x for x in idx if not x.get("is_prerelease"))
        b = next(x for x in rel["builds"] if x["os"] == "linux" and x["arch"] == "arm64")
        name = os.path.basename(b["url"])
        sums = get(rel["url_shasums"]).decode()
        sha = next((l.split()[0] for l in sums.splitlines() if l.endswith(" " + name)), None)
        return [("any", rel["version"], b["url"], name, sha)]
    return []


def unpack(path, name, dest):
    """-> format ("tar.gz", "zip", "bin")."""
    if name.endswith((".tar.gz", ".tgz")):
        with tarfile.open(path, "r:gz") as t: t.extractall(dest, filter="tar")
        return "tar.gz"
    if name.endswith(".zip"):
        with zipfile.ZipFile(path) as z:
            for i in z.infolist():
                z.extract(i, dest)
                mode = i.external_attr >> 16
                if mode: os.chmod(os.path.join(dest, i.filename), mode & 0o7777)
        return "zip"
    shutil.copy(path, os.path.join(dest, "bin.raw"))
    return "bin"


def find(dest, prog):
    """The program's file: one in a bin/ directory first, then the shallowest (Node.js has
    lib/node_modules/npm/bin/npm too, a shim that fails when started from bin/; npm is bin/npm)."""
    hits = []
    for d, _, fs in os.walk(dest):
        if prog in fs and (os.access(os.path.join(d, prog), os.X_OK) or os.path.isfile(os.path.join(d, prog))):
            hits.append(os.path.relpath(os.path.join(d, prog), dest))
    hits.sort(key=lambda h: (os.path.basename(os.path.dirname(h)) != "bin", h.count(os.sep), h))
    return hits[0] if hits else None
    return None


def runs(root, binpath, prog, check=None, tree=None):
    """--version (or check) under lxrun with the file (or the whole tree it is in) copied into
    the root: (ok, first line or why)."""
    tmp = os.path.join(root, "tmp", "catalog-" + prog)
    shutil.rmtree(tmp, ignore_errors=True); os.makedirs(tmp)
    src = tree or os.path.dirname(binpath)
    shutil.copytree(src, tmp, dirs_exist_ok=True, symlinks=True)
    exe = "/tmp/catalog-" + prog + "/" + os.path.relpath(binpath, src).replace(os.sep, "/")
    os.chmod(os.path.join(root, exe.lstrip("/")), 0o755)
    import time
    t0 = time.time()
    try:
        p = subprocess.run([LXRUN, root, exe] + (check or ["--version"]), capture_output=True, timeout=300,
                           env=dict(os.environ, LXRUN_QUIET="1", HOME="/root"))
        out = (p.stdout + p.stderr).decode("utf-8", "replace").strip()
        if p.returncode == 0 and out: return True, out.splitlines()[0][:110]
        tail = " | ".join(out.splitlines()[-3:])[:300]
        return False, f"rc {p.returncode} after {time.time() - t0:.0f} s ({os.path.basename(root)}): {tail}"
    except subprocess.TimeoutExpired:
        return False, f"timeout ({os.path.basename(root)})"
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main():
    deb, alp, out_path = sys.argv[1:4]
    catalog, report = [], []
    for r in R:
        if r.get("skip"): continue
        try: variants = resolve(r)
        except Exception as e:
            report.append(f"{r['id']:12} RESOLVE FAILED {e}"); continue
        entry = dict(id=r["id"], name=r["name"], category=r["cat"], description=r["desc"], homepage=r["home"],
                     tree=bool(r.get("tree")), variants={}, **({"env": r["env"]} if r.get("env") else {}), **({"setup": r["setup"]} if r.get("setup") else {}), **({"rev": r["rev"]} if r.get("rev") else {}), **({"experimental": True} if r.get("experimental") else {}))
        for libc, ver, url, name, upstream in variants:
            work = tempfile.mkdtemp()
            try:
                f = os.path.join(work, "dl")
                with open(f, "wb") as o: o.write(get(url))
                sha = hashlib.sha256(open(f, "rb").read()).hexdigest()
                if upstream and upstream != sha:
                    report.append(f"{r['id']:12} {libc:5} CHECKSUM MISMATCH"); continue
                x = os.path.join(work, "x"); os.makedirs(x)
                fmt = unpack(f, name, x)
                if fmt == "bin":
                    os.rename(os.path.join(x, "bin.raw"), os.path.join(x, r["bins"][0].split(":")[-1]))
                bins = {}
                for spec in r["bins"]:
                    prog, _, fname = spec.partition(":")
                    rel = find(x, fname or prog)
                    if rel: bins[prog] = rel
                first = r["bins"][0].split(":")[0]
                if first not in bins:
                    report.append(f"{r['id']:12} {libc:5} {first} not in {name}"); continue
                main_bin = os.path.join(x, bins[first])
                roots = [deb] if libc == "glibc" else [alp] if libc == "musl" else [deb, alp]
                seen = [runs(rt, main_bin, first, r.get("check"), x if r.get("tree") else None) for rt in roots]
                ok = all(s[0] for s in seen)
                why = next((s[1] for s in seen if not s[0]), "")
                report.append(f"{r['id']:12} {libc:5} {ver:12} {'ok' if ok else 'FAILS TO RUN'}  {'checked' if upstream else 'no upstream sum'}  {seen[0][1] if ok else why}")
                if not ok: continue
                top = r["top"] if "top" in r else os.path.commonpath(list(bins.values())).split(os.sep)[0] if r.get("tree") else ""
                entry["variants"][libc] = dict(version=ver, url=url, sha256=sha, size=os.path.getsize(f), format=fmt,
                                               upstreamChecksum=bool(upstream), bins=bins, treeTop=top,
                                               **({"deps": r["deps"][libc]} if libc in r.get("deps", {}) else {}))
            except Exception as e:
                report.append(f"{r['id']:12} {libc:5} ERROR {e}")
            finally:
                shutil.rmtree(work, ignore_errors=True)
        if entry["variants"]: catalog.append(entry)
    print("\n".join(report))
    with open(out_path, "w") as o: json.dump(dict(version=1, programs=catalog), o, indent=1)
    print(f"== {len(catalog)} programs in {out_path}")


if __name__ == "__main__":
    main()
