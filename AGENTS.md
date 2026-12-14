# Instructions for coding agents

Before doing anything in this repo, read:

1. [docs/handoff/HANDOFF.md](docs/handoff/HANDOFF.md) – problem, architecture, setup, and the owner's standing rules.
2. [docs/handoff/STATUS.md](docs/handoff/STATUS.md) – what's built, open PRs, known bugs, decisions waiting on the owner, next work.

The rules that matter most:

- $0 only: free tiers, never paid services. Flag anything that needs a credit card.
- Never merge into `main` without the owner's (Rehaan, `bhavani-sankara`) explicit OK. One branch + one PR per feature.
- Ask the owner (options + a recommendation) before any provider / infrastructure / architecture choice.
- Find the root cause before fixing. No hard-coded, location-specific tuning. No hand-typed country lists.
- Signal is read only through `lib/signal/signal_provider.dart`. Keep the mock signal data until the owner says otherwise.
- Never put secrets in the repo. Only `supabase secrets set` is manual; migrations and functions auto-deploy on merge to `main`.
- After UI work, share screenshots / short clips.

Checks (CI runs them on every PR): `flutter analyze --no-fatal-infos`, `flutter test`, `./tool/test_db.sh`, `tool/test_*.mjs`, `tool/test_*.py`.
