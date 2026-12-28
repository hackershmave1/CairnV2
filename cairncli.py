#!/usr/bin/env python3
"""cairncli — operator CLI for running Cairn campaigns.

A thin layer over Cairn's documented HTTP API + Docker (docs/adr/0001).
Credentials are NEVER written to a campaign file (docs/adr/0002): they are pasted
or read from a gitignored --creds-file and injected into the POST only. Stdlib-only.

Run from the Cairn deployment root. Subcommands:
  setup     fill a target into every goal, confirm backend, bring stack up, launch
  launch    launch one filled goal (optionally seed a prior report + inject creds)
  hint      inject a hint into a running project
  fetch     copy a finished stage's worker workspace (+ worker.log) into campaigns/<name>/artifacts/
  logs      print or save a stage's activity from the dispatcher log (or the full log, with --dispatcher)
  wait      poll a project until it finishes
  status    list projects (optionally filtered by a title substring)
  chain     run stages in order: launch -> wait -> fetch -> seed next -> ...
  organize  one-time: tidy scattered run data into campaigns/<name>/{...}
"""
from __future__ import annotations
import argparse, getpass, glob, json, os, re, shutil, subprocess, sys, time
import urllib.error
import urllib.request

DEFAULT_SERVER = os.environ.get("CAIRN_SERVER", "http://localhost:8000")
WORKER_PREFIX = "cairn-dispatch-"
WORKSPACE = "/home/kali/workspace"
CREDS_TOKEN = "<TEST_CREDENTIALS>"
UNAUTH = "none (unauthenticated assessment)"

# --------------------------------------------------------------------------
# Pure helpers (unit-tested; no network, no filesystem side effects)
# --------------------------------------------------------------------------

def normalize_selection(s):
    """Tolerate quotes/commas in a goal selection: '"00"' -> ['00']; '00,02' -> ['00','02']."""
    return s.replace('"', '').replace("'", '').replace(',', ' ').split()


def parse_creds(text):
    """Parse username=/password= lines -> 'username: U, password: P'. Raises if neither present."""
    u = p = ''
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith('#') or '=' not in line:
            continue
        k, v = line.split('=', 1)
        k = k.strip().lower(); v = v.strip()
        if k in ('username', 'user', 'email'):
            u = v
        elif k in ('password', 'pass', 'pw'):
            p = v
    if not u and not p:
        raise ValueError("creds file has no username=/password= lines")
    return f"username: {u}, password: {p}"


def fill_goal_obj(tpl, subs):
    """Substitute the non-secret placeholders on a goal dict; leave CREDS_TOKEN in place."""
    d = json.loads(json.dumps(tpl))  # deep copy

    def sub(s):
        for k, v in subs.items():
            s = s.replace(k, v)
        return s

    for k in ('title', 'origin', 'goal'):
        if isinstance(d.get(k), str):
            d[k] = sub(d[k])
    for h in d.get('hints', []):
        if isinstance(h, dict) and isinstance(h.get('content'), str):
            h['content'] = sub(h['content'])
    return d


def build_body(goal, creds_text=None, seed_text=None, seed_name=None,
               seed_creator='prior-stage', seed_cap=8000):
    """Build the POST /projects body: resolve the creds token, append an optional seed hint.

    Works on the parsed object, so any value (quotes, backslashes, newlines) is JSON-safe.
    Raises ValueError if a required field ends up empty.
    """
    d = json.loads(json.dumps(goal))  # deep copy
    creds = creds_text or UNAUTH
    for k in ('title', 'origin', 'goal'):
        if isinstance(d.get(k), str):
            d[k] = d[k].replace(CREDS_TOKEN, creds)
    d.setdefault('hints', [])
    for h in d['hints']:
        if isinstance(h, dict) and isinstance(h.get('content'), str):
            h['content'] = h['content'].replace(CREDS_TOKEN, creds)
    if seed_text:
        t = seed_text
        if len(t) > seed_cap:
            t = t[:seed_cap] + "\n\n...[truncated — see artifacts/]"
        label = seed_name or "the prior stage"
        d['hints'].append({
            'content': f"Context carried from {label}. Leads to re-verify, not confirmed facts:\n\n{t}",
            'creator': seed_creator,
        })
    for k in ('title', 'origin', 'goal'):
        if not (isinstance(d.get(k), str) and d[k].strip()):
            raise ValueError(f"goal is missing a non-empty '{k}'")
    return d


def project_id(resp):
    return resp.get('id') or (resp.get('project') or {}).get('id') or '?'


def worker(pid):
    return WORKER_PREFIX + pid


def host_from_target(target):
    return re.sub(r'[^A-Za-z0-9._-]', '_', re.sub(r'^[a-z]+://', '', target).split('/')[0])


def base_domain(host):
    """Best-effort registrable domain: the last two labels (e.g. app.x.kurocyber.com -> kurocyber.com).

    Heuristic — wrong for multi-part TLDs like co.uk; pass --scope for those.
    """
    parts = host.split('.')
    return '.'.join(parts[-2:]) if len(parts) >= 2 else host


def scope_text(target, subdomains=False):
    """The <SCOPE> string: a single host by default, or the whole domain + subdomains."""
    if subdomains:
        bd = base_domain(host_from_target(target))
        return (f"the domain {bd} and all its subdomains (e.g. *.{bd}), including {target}; "
                f"do not test any other domain or third-party service")
    return f"{target} and its same-origin API only; do not test any other host, subdomain, or third-party service"


# --------------------------------------------------------------------------
# IO helpers
# --------------------------------------------------------------------------

def die(msg, code=1):
    print(f"ERROR: {msg}", file=sys.stderr)
    sys.exit(code)


def require_deployment_root():
    if not (os.path.isfile('docker-compose.yaml') and os.path.isfile('dispatch.yaml')):
        die("run from the Cairn deployment root (dispatch.yaml / docker-compose.yaml not found).")


def ensure_campaigns_gitignored():
    lines = open('.gitignore', encoding='utf-8').read().splitlines() if os.path.isfile('.gitignore') else []
    if 'campaigns/' in lines:
        return
    with open('.gitignore', 'a', encoding='utf-8') as fh:
        fh.write('campaigns/\n')
    print("Added 'campaigns/' to .gitignore (run data holds creds — keep it local).")


def resolve_goal(campaign, num):
    hits = sorted(glob.glob(f"campaigns/{campaign}/goals/{num}-*.json"))
    return hits[0] if hits else None


def read_creds_file(path):
    if not os.path.isfile(path):
        die(f"--creds-file not found: {path}")
    return parse_creds(open(path, encoding='utf-8').read())


def http_get(server, path, timeout=10):
    with urllib.request.urlopen(server + path, timeout=timeout) as r:
        return json.loads(r.read().decode())


def http_post(server, path, obj, timeout=30):
    data = json.dumps(obj).encode()
    req = urllib.request.Request(server + path, data=data,
                                 headers={'Content-Type': 'application/json'}, method='POST')
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        body = e.read().decode(errors='replace')
        die(f"{path} -> HTTP {e.code}: {body[:600]}")


def server_reachable(server, tries=1, interval=2):
    for _ in range(tries):
        try:
            http_get(server, '/projects', timeout=3)
            return True
        except Exception:
            if tries > 1:
                time.sleep(interval)
    return False


def wait_for(server, pid, timeout=2700, interval=20):
    """Poll /projects until pid's status is not 'active'. Returns the status, or None on timeout."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            projs = http_get(server, '/projects')
        except Exception:
            time.sleep(interval); continue
        st = next((p['status'] for p in projs if p['id'] == pid), None)
        if st is not None and st != 'active':
            return st
        time.sleep(interval)
    return None


def confirm(q, assume_yes=False):
    if assume_yes:
        return True
    try:
        return input(f"{q} [y/N] ").strip().lower() in ('y', 'yes')
    except EOFError:
        return False


def ask(prompt, default=''):
    try:
        a = input(f"{prompt} [{default}]: " if default else f"{prompt}: ").strip()
    except EOFError:
        a = ''
    return a or default


def title_key(t):
    """The stable part of a project title: the phase label before the ' — <target>' suffix."""
    return (t or '').split(' — ')[0].strip()


def match_project(projects, goal_title):
    """Newest project whose title phase matches the goal's (tolerant of the target suffix). pid or None."""
    key = title_key(goal_title)
    hits = [p for p in projects if title_key(p.get('title')) == key]
    return hits[-1]['id'] if hits else None


def project_for_goal(server, campaign, num, pid=None):
    """Resolve (pid, goal_file) for a stage. Prefer an explicit pid; else match by title phase."""
    g = resolve_goal(campaign, num)
    if not g:
        die(f"no goal matching '{num}' in campaigns/{campaign}/goals/")
    if pid:
        return pid, g
    title = json.load(open(g, encoding='utf-8'))['title']
    found = match_project(http_get(server, '/projects'), title)
    if not found:
        die(f"no project matching {title_key(title)!r} — launch stage {num} first, or pass --pid proj_NNN")
    return found, g


def filter_log(text, pid):
    """Lines of a dispatcher log that concern one project (every line is tagged project=proj_NNN)."""
    return [ln for ln in text.splitlines() if pid in ln]


def dispatcher_log_text():
    res = subprocess.run(['docker', 'compose', 'logs', 'cairn-dispatcher'], capture_output=True, text=True)
    return res.stdout + res.stderr


def save_stage_log(pid, dest):
    """Best-effort: write this project's slice of the dispatcher log to dest/dispatcher.log.

    The worker container's PID 1 is `sleep infinity` and the agent runs via `docker exec`,
    so `docker logs <worker>` is empty — the real trace lives in the dispatcher log.
    """
    try:
        lines = filter_log(dispatcher_log_text(), pid)
        path = os.path.join(dest, 'dispatcher.log')
        with open(path, 'w', encoding='utf-8') as fh:
            fh.write("\n".join(lines) + ("\n" if lines else ""))
        return path
    except Exception:
        return None


def do_fetch(server, campaign, num, pid=None):
    """Resolve the project for a goal, docker cp its workspace out, and save its dispatcher log.

    Returns (pid, dest_dir, report_path_or_None).
    """
    pid, g = project_for_goal(server, campaign, num, pid)
    dest = f"campaigns/{campaign}/artifacts/{pid}"
    os.makedirs(dest, exist_ok=True)
    try:
        subprocess.run(['docker', 'cp', f"{worker(pid)}:{WORKSPACE}/.", dest],
                       check=True, capture_output=True, text=True)
    except subprocess.CalledProcessError as e:
        die(f"docker cp failed for {worker(pid)}: {(e.stderr or '').strip()}")
    save_stage_log(pid, dest)
    base = os.path.basename(g)[:-5]
    rep = os.path.join(dest, f"REPORT-{base}.md")
    return pid, dest, (rep if os.path.isfile(rep) else None)


# --------------------------------------------------------------------------
# Commands
# --------------------------------------------------------------------------

def cmd_setup(a):
    require_deployment_root()
    if not os.path.isdir('goals'):
        die("goals/ not found — pull the template library first.")
    creds_text = read_creds_file(a.creds_file) if a.creds_file else ''
    name, target, scope, auth, collector, launch = a.name, a.target, a.scope, a.auth, a.collector, a.launch
    subdomains = a.subdomains

    if target is None and sys.stdin.isatty():
        print("=== Cairn campaign setup ===")
        while not target:
            target = input("a) Target URL (https://...): ").strip()
        name = name or ask("Campaign name", host_from_target(target))
        print("b) Which goals? (each becomes its own Cairn project)")
        for t in sorted(glob.glob("goals/[0-9][0-9]-*.json")):
            b = os.path.basename(t)[:-5]
            print(f"    {b[:2]}  {b[3:].replace('-', ' ')}")
        launch = launch or ask("Pick numbers (e.g. 00 02 04), or all", "all")
        if not creds_text:
            print("c) Login details for the test environment:")
            print("    1) paste username + password")
            print("    2) n/a (test unauthenticated)")
            if ask("Choose 1 or 2", "2") == "1":
                uname = input("   username: ").strip()
                pw = getpass.getpass("   password: ")
                lp = ask("   login path/URL (optional, e.g. /login)", "")
                auth = auth or (f"log in at {lp} using the provided test credentials" if lp
                                else "log in using the provided test credentials via the standard login flow")
                creds_text = f"username: {uname}, password: {pw}"
                print("   (creds kept in memory, sent only in the launch request — not written to any file)")
        if not subdomains:
            subdomains = ask("   Include ALL subdomains of the target domain in scope?", "n").lower().startswith('y')
        scope = scope or ask("   Scope", scope_text(target, subdomains))
        sel = [s.lower() for s in normalize_selection(launch)]
        if 'all' in sel or '05' in sel:
            collector = collector or ask("   OOB collector for blind SSRF (05), blank to skip", "")

    if not target:
        die("--target is required (non-interactive).")
    name = name or host_from_target(target)
    scope = scope or scope_text(target, subdomains)
    if creds_text:
        auth = auth or "log in using the provided test credentials via the standard login flow"
    else:
        auth = auth or "no credentials provided (test unauthenticated)"
    collector = collector or "(not configured — pass --collector to enable blind-SSRF confirmation)"
    launch = launch or ("all" if a.yes else "ask")

    dy = open('dispatch.yaml', encoding='utf-8').read()
    print("\n== Backend ==")
    if 'openrouter.ai' not in dy:
        die("dispatch.yaml does NOT reference openrouter.ai.\n"
            "Copy your OpenRouter template in and add your key:  cp examples/dispatch.openrouter.yaml dispatch.yaml")
    m = re.search(r'^\s*PI_MODEL:\s*"?([^"#\n]+)', dy, re.M)
    model = m.group(1).strip() if m else "<unset>"
    print(f"dispatch.yaml uses OpenRouter via the pi worker; model: {model}")
    if not re.search(r'^\s*PI_API_KEY:\s*"?sk-or-', dy, re.M):
        print("WARNING: no sk-or- key detected — the run will fail auth until you set one.", file=sys.stderr)
    if not confirm(f"Use OpenRouter (model {model})?", a.yes):
        die("Aborted.")

    dest = f"campaigns/{name}/goals"
    os.makedirs(dest, exist_ok=True)
    ensure_campaigns_gitignored()
    print(f"\n== Filling goals -> {dest} (credentials-free) ==")
    for t in sorted(glob.glob("goals/[0-9][0-9]-*.json")):
        b = os.path.basename(t)[:-5]
        subs = {'<TARGET_ORIGIN>': target, '<SCOPE>': scope, '<AUTH_METHOD>': auth,
                '<REPORT_PATH>': f"{WORKSPACE}/REPORT-{b}.md", '<COLLECTOR>': collector}
        obj = fill_goal_obj(json.load(open(t, encoding='utf-8')), subs)
        with open(f"{dest}/{b}.json", 'w', encoding='utf-8') as fh:
            json.dump(obj, fh, ensure_ascii=False, indent=2); fh.write('\n')
        print(f"  filled {b}")
    print(f"Goals filled for: {target}")

    if launch == "ask":
        print("\nFilled goals:")
        for g in sorted(glob.glob(f"{dest}/*.json")):
            print("  " + os.path.basename(g))
        try:
            launch = input("Launch which? [all / none / 00 02 04] (default: none) ").strip() or "none"
        except EOFError:
            launch = "none"
    sel = normalize_selection(launch)
    if not sel or (len(sel) == 1 and sel[0].lower() == "none"):
        tail = f" --creds-file {a.creds_file}" if a.creds_file else ""
        print(f"\nFilled only — launch later with:\n  ./cairncli launch {name} <NN>{tail}")
        return

    print("\n== Docker stack ==")
    running = 'cairn-server' in subprocess.run(['docker', 'compose', 'ps', '--status', 'running'],
                                               capture_output=True, text=True).stdout
    if not running:
        if not confirm("Stack not running. Start it (docker compose up -d --build)?", a.yes):
            print("Not started; nothing launched."); return
        subprocess.run(['docker', 'compose', 'up', '-d', '--build'], check=True)
    if not server_reachable(a.server, tries=30):
        die(f"server not reachable at {a.server}")
    print("Reminder: confirm your OpenRouter credit cap AND workspace guardrail are raised before a big run.")

    print("\n== Launch ==")
    if len(sel) == 1 and sel[0].lower() == "all":
        nums = [os.path.basename(x)[:2] for x in sorted(glob.glob(f"{dest}/*.json"))]
    else:
        nums = sel
    for n in nums:
        g = resolve_goal(name, n)
        if not g:
            print(f"  no goal matching '{n}'"); continue
        body = build_body(json.load(open(g, encoding='utf-8')), creds_text or None)
        pid = project_id(http_post(a.server, '/projects', body))
        print(f"  launched {os.path.basename(g)} -> project {pid}")
    print(f"\nWatch: {a.server}")


def cmd_launch(a):
    require_deployment_root()
    g = resolve_goal(a.campaign, a.num)
    if not g:
        die(f"no goal matching '{a.num}' in campaigns/{a.campaign}/goals/")
    seed = a.seed
    if a.seed_last and not seed:
        cands = sorted(glob.glob(f"campaigns/{a.campaign}/artifacts/**/REPORT-*.md", recursive=True),
                       key=os.path.getmtime)
        seed = cands[-1] if cands else None
        print(f"Seeding newest report: {seed}" if seed
              else f"No REPORT-*.md under campaigns/{a.campaign}/artifacts/ — launching without a seed.")
    seed_text = seed_name = None
    if seed:
        if not os.path.isfile(seed):
            die(f"seed file not found: {seed}")
        seed_text = open(seed, encoding='utf-8').read()
        seed_name = os.path.basename(seed)
    creds_text = read_creds_file(a.creds_file) if a.creds_file else None
    body = build_body(json.load(open(g, encoding='utf-8')), creds_text, seed_text, seed_name, a.creator, a.cap)
    pid = project_id(http_post(a.server, '/projects', body))
    print(f"launched {os.path.basename(g)} -> project {pid}  —  watch at {a.server}")


def cmd_hint(a):
    src = a.content
    content = (open(src[1:], encoding='utf-8').read() if src.startswith('@') else src).strip()
    if not content:
        die("hint content is empty")
    r = http_post(a.server, f"/projects/{a.pid}/hints", {'content': content, 'creator': a.creator})
    print(json.dumps(r))


def cmd_fetch(a):
    require_deployment_root()
    pid, dest, rep = do_fetch(a.server, a.campaign, a.num, a.pid)
    print(f"copied {worker(pid)}:{WORKSPACE}/ -> {dest}/ (incl. dispatcher.log for this project)")
    print(f"report: {rep}" if rep else "report: (none written yet by this stage)")


def cmd_logs(a):
    require_deployment_root()
    if a.dispatcher:
        cmd = ['docker', 'compose', 'logs']
        if a.follow:
            cmd.append('-f')
        cmd.append('cairn-dispatcher')
        subprocess.run(cmd)
        return
    if not (a.campaign and a.num):
        die("logs needs <campaign> <num> (or use --dispatcher)")
    # A stage's activity is the dispatcher log filtered to its project id (the worker
    # container is silent: PID 1 is `sleep infinity`, the agent runs via docker exec).
    pid, _ = project_for_goal(a.server, a.campaign, a.num, a.pid)
    if a.follow:
        proc = subprocess.Popen(['docker', 'compose', 'logs', '-f', 'cairn-dispatcher'],
                                stdout=subprocess.PIPE, text=True)
        try:
            for line in proc.stdout:
                if pid in line:
                    sys.stdout.write(line); sys.stdout.flush()
        except KeyboardInterrupt:
            pass
        finally:
            proc.terminate()
        return
    lines = filter_log(dispatcher_log_text(), pid)
    if a.save:
        dest = f"campaigns/{a.campaign}/artifacts/{pid}"
        os.makedirs(dest, exist_ok=True)
        path = os.path.join(dest, 'dispatcher.log')
        with open(path, 'w', encoding='utf-8') as fh:
            fh.write("\n".join(lines) + ("\n" if lines else ""))
        print(f"saved {path} ({len(lines)} lines for {pid})")
    elif not lines:
        print(f"(no dispatcher lines yet for {pid})")
    else:
        sys.stdout.write("\n".join(lines) + "\n")


def cmd_wait(a):
    st = wait_for(a.server, a.pid, a.timeout, a.interval)
    if st is None:
        die(f"timed out after {a.timeout}s waiting for {a.pid}", 2)
    print(f"{a.pid}: {st}")


def cmd_status(a):
    for p in http_get(a.server, '/projects'):
        if a.filter and a.filter.lower() not in p.get('title', '').lower():
            continue
        print(f"{p['id']:10} {p['status']:10} {p.get('title', '')}")


def cmd_chain(a):
    require_deployment_root()
    nums = []
    for n in a.nums:
        nums += normalize_selection(n)
    creds_text = read_creds_file(a.creds_file) if a.creds_file else None
    if not server_reachable(a.server):
        die(f"server not reachable at {a.server} — run ./cairncli setup or docker compose up -d")
    print(f"Chain for '{a.campaign}': {' '.join(nums)}")
    print("Each stage: launch -> wait for completion -> fetch report -> seed into the next.")
    print("This is autonomous multi-stage spend — ensure your OpenRouter guardrail is raised.")
    if not confirm("Proceed?", a.yes):
        die("Aborted.")
    prev_text = prev_name = None
    for n in nums:
        g = resolve_goal(a.campaign, n)
        if not g:
            die(f"no goal matching '{n}' in campaigns/{a.campaign}/goals/")
        base = os.path.basename(g)[:-5]
        print(f"\n== stage {n} ({base}) ==")
        body = build_body(json.load(open(g, encoding='utf-8')), creds_text, prev_text, prev_name)
        pid = project_id(http_post(a.server, '/projects', body))
        print(f"  launched -> project {pid}; waiting (timeout {a.timeout}s, poll {a.interval}s)...")
        st = wait_for(a.server, pid, a.timeout, a.interval)
        if st is None:
            die(f"  stage {n} did not finish within {a.timeout}s — chain halted (project {pid} still running).", 2)
        print(f"  stage {n} finished: {st}")
        _, dest, rep = do_fetch(a.server, a.campaign, n, pid)
        if not rep:
            die(f"  stage {n} wrote no report under {dest} — chain halted (nothing to seed forward).", 2)
        print(f"  fetched report: {rep}")
        prev_text = open(rep, encoding='utf-8').read()
        prev_name = f"stage {n} ({base})"
    print("\nChain complete.")


def cmd_organize(a):
    require_deployment_root()
    camp = f"campaigns/{a.name}"
    os.makedirs(camp, exist_ok=True)

    def move(src, dst):
        if os.path.isdir(src) and not os.path.exists(dst):
            shutil.move(src, dst)

    move('causematch_goals', f"{camp}/goals")
    move('evidence', f"{camp}/evidence")
    os.makedirs(f"{camp}/monitor", exist_ok=True)
    for m in glob.glob('cairn-monitor-*/'):
        if os.path.isdir(m):
            shutil.move(m, f"{camp}/monitor/" + os.path.basename(m.rstrip('/')))
    os.makedirs(f"{camp}/artifacts", exist_ok=True)
    for p in glob.glob('artifacts/cairn-dispatch-proj_*'):
        if os.path.isdir(p):
            shutil.move(p, f"{camp}/artifacts/" + os.path.basename(p))
    dup = 'artifacts/causematch_artifacts'
    dupdest = f"{camp}/_artifacts_DUPLICATE_review_then_delete"
    if os.path.isdir(dup) and not os.path.exists(dupdest):
        shutil.move(dup, dupdest)
    if os.path.isdir('artifacts') and not os.listdir('artifacts'):
        os.rmdir('artifacts')
    for sub in ('goals', 'artifacts', 'evidence', 'monitor'):
        d = f"campaigns/_TEMPLATE/{sub}"
        os.makedirs(d, exist_ok=True)
        open(os.path.join(d, '.gitkeep'), 'a').close()
    ensure_campaigns_gitignored()
    print("=== new layout ===")
    for d in sorted(glob.glob('campaigns/*') + glob.glob('campaigns/*/*')):
        if os.path.isdir(d):
            print("  " + d)


# --------------------------------------------------------------------------

def build_parser():
    p = argparse.ArgumentParser(prog='cairncli', description='Operator CLI for Cairn campaigns.')
    sub = p.add_subparsers(dest='cmd', required=True)

    def add_server(sp):
        sp.add_argument('--server', default=DEFAULT_SERVER, help='Cairn server (default: %(default)s)')

    s = sub.add_parser('setup', help='fill a target into goals, confirm backend, launch')
    for f in ('--name', '--target', '--scope', '--auth', '--collector', '--creds-file', '--launch'):
        s.add_argument(f)
    s.add_argument('--subdomains', action='store_true', help='include all subdomains of the target domain in scope')
    s.add_argument('--yes', action='store_true')
    add_server(s); s.set_defaults(func=cmd_setup)

    s = sub.add_parser('launch', help='launch one filled goal')
    s.add_argument('campaign'); s.add_argument('num')
    s.add_argument('--seed'); s.add_argument('--seed-last', action='store_true')
    s.add_argument('--creator', default='prior-stage'); s.add_argument('--creds-file')
    s.add_argument('--cap', type=int, default=8000)
    add_server(s); s.set_defaults(func=cmd_launch)

    s = sub.add_parser('hint', help='inject a hint into a project')
    s.add_argument('pid'); s.add_argument('content', help='text, or @file')
    s.add_argument('--creator', default='operator')
    add_server(s); s.set_defaults(func=cmd_hint)

    s = sub.add_parser('fetch', help="copy a stage's worker workspace (+ dispatcher.log) into artifacts/")
    s.add_argument('campaign'); s.add_argument('num')
    s.add_argument('--pid', help='target this project id directly, skipping the title match')
    add_server(s); s.set_defaults(func=cmd_fetch)

    s = sub.add_parser('logs', help="print/save a stage's activity from the dispatcher log")
    s.add_argument('campaign', nargs='?'); s.add_argument('num', nargs='?')
    s.add_argument('--dispatcher', action='store_true', help='show the full dispatcher log, not one project')
    s.add_argument('--follow', action='store_true', help='stream live')
    s.add_argument('--save', action='store_true', help='write to campaigns/<c>/artifacts/<pid>/dispatcher.log')
    s.add_argument('--pid', help='target this project id directly, skipping the title match')
    add_server(s); s.set_defaults(func=cmd_logs)

    s = sub.add_parser('wait', help='poll a project until it finishes')
    s.add_argument('pid'); s.add_argument('--timeout', type=int, default=2700)
    s.add_argument('--interval', type=int, default=20)
    add_server(s); s.set_defaults(func=cmd_wait)

    s = sub.add_parser('status', help='list projects')
    s.add_argument('filter', nargs='?', default='')
    add_server(s); s.set_defaults(func=cmd_status)

    s = sub.add_parser('chain', help='run stages in order, seeding each into the next')
    s.add_argument('campaign'); s.add_argument('nums', nargs='+')
    s.add_argument('--creds-file'); s.add_argument('--yes', action='store_true')
    s.add_argument('--timeout', type=int, default=2700); s.add_argument('--interval', type=int, default=20)
    add_server(s); s.set_defaults(func=cmd_chain)

    s = sub.add_parser('organize', help='tidy scattered run data into campaigns/<name>/')
    s.add_argument('name', nargs='?', default='causematch')
    s.set_defaults(func=cmd_organize)
    return p


def main(argv=None):
    args = build_parser().parse_args(argv)
    args.func(args)


if __name__ == '__main__':
    main()
