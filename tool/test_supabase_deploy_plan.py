"""Tests tool/supabase_deploy_plan.sh (what the Deploy Supabase workflow ships).

Builds a throwaway git repo with a supabase/ folder, makes changes, and checks
the plan. Run: python3 tool/test_supabase_deploy_plan.py
"""
import os
import pathlib
import subprocess
import tempfile

SCRIPT = pathlib.Path(__file__).resolve().parent / "supabase_deploy_plan.sh"


def git(repo, *args):
    return subprocess.run(["git", "-C", repo, *args], check=True,
                          capture_output=True, text=True).stdout.strip()


def write(repo, path, text="x"):
    p = pathlib.Path(repo, path)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)


def commit(repo, msg):
    git(repo, "add", "-A")
    git(repo, "commit", "-qm", msg)
    return git(repo, "rev-parse", "HEAD")


def plan(repo, **env):
    with tempfile.NamedTemporaryFile("r", delete=False) as f:
        out = f.name
    e = {k: v for k, v in os.environ.items() if k != "GITHUB_REPOSITORY"}
    e.update(GITHUB_OUTPUT=out, **env)
    subprocess.run(["bash", str(SCRIPT)], cwd=repo, env=e, check=True, capture_output=True)
    lines = pathlib.Path(out).read_text().splitlines()
    os.unlink(out)
    return dict(l.split("=", 1) for l in lines)


def main():
    with tempfile.TemporaryDirectory() as repo:
        git(repo, "init", "-q")
        git(repo, "config", "user.email", "t@t")
        git(repo, "config", "user.name", "t")
        for fn in ("route", "search", "nearest-help"):
            write(repo, f"supabase/functions/{fn}/index.ts")
        write(repo, "supabase/functions/_shared/http.ts")
        write(repo, "supabase/migrations/001_a.sql")
        write(repo, "supabase/config.toml")
        write(repo, "lib/app.dart")
        write(repo, ".github/workflows/deploy-supabase.yml", "env:\n  PROJECT_REF: oldref\n")
        base = commit(repo, "start")

        # Nothing deployed before -> everything.
        p = plan(repo)
        assert p == {"base": "", "migrations": "true",
                     "functions": "nearest-help route search"}, p

        # Manual run -> everything, even with a base.
        p = plan(repo, MANUAL="true", BASE=base)
        assert p["migrations"] == "true" and p["functions"] == "nearest-help route search", p

        # App-only change -> nothing.
        write(repo, "lib/app.dart", "y")
        commit(repo, "app only")
        p = plan(repo, BASE=base)
        assert p == {"base": base, "migrations": "false", "functions": ""}, p

        # One function changed (across two commits) -> just that one.
        write(repo, "supabase/functions/route/index.ts", "y")
        commit(repo, "route")
        write(repo, "supabase/functions/route/helper.ts", "z")
        commit(repo, "route helper")
        p = plan(repo, BASE=base)
        assert p["functions"] == "route" and p["migrations"] == "false", p

        # New migration -> db push, functions untouched since the last deploy.
        base2 = git(repo, "rev-parse", "HEAD")
        write(repo, "supabase/migrations/002_b.sql")
        commit(repo, "migration")
        p = plan(repo, BASE=base2)
        assert p == {"base": base2, "migrations": "true", "functions": ""}, p

        # Shared code changed -> every function.
        base3 = git(repo, "rev-parse", "HEAD")
        write(repo, "supabase/functions/_shared/http.ts", "y")
        commit(repo, "shared")
        p = plan(repo, BASE=base3)
        assert p["functions"] == "nearest-help route search", p

        # A deleted function is not deployed (and doesn't crash the plan).
        base4 = git(repo, "rev-parse", "HEAD")
        git(repo, "rm", "-rq", "supabase/functions/search")
        commit(repo, "drop search")
        p = plan(repo, BASE=base4)
        assert p["functions"] == "", p

        # Unknown base (e.g. history rewritten) -> everything, safely.
        p = plan(repo, BASE="0" * 40)
        assert p["base"] == "" and p["functions"] == "nearest-help route", p

        # Moved to a new project (PROJECT_REF changed) -> everything, even
        # though nothing under supabase/ changed.
        base5 = git(repo, "rev-parse", "HEAD")
        write(repo, ".github/workflows/deploy-supabase.yml", "env:\n  PROJECT_REF: newref\n")
        commit(repo, "new project")
        p = plan(repo, BASE=base5)
        assert p == {"base": base5, "migrations": "true",
                     "functions": "nearest-help route"}, p

        # Same project, workflow edited elsewhere -> back to normal diffing.
        base6 = git(repo, "rev-parse", "HEAD")
        write(repo, ".github/workflows/deploy-supabase.yml", "# note\nenv:\n  PROJECT_REF: newref\n")
        commit(repo, "workflow comment")
        p = plan(repo, BASE=base6)
        assert p == {"base": base6, "migrations": "false", "functions": ""}, p

    print("supabase_deploy_plan: all checks passed")


if __name__ == "__main__":
    main()
