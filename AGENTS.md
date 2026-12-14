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

## How to work here (the loop)

The person driving you won't hand out tasks one by one. Run this loop yourself:

1. **First session only:** read the two handoff docs and skim the code they point to. If something in the docs doesn't match the code, fix the docs in your first PR and mention it in your report.
2. **Pick the next task yourself:** take the highest item in STATUS.md section 7 ("Suggested next work") that is **not** marked 🛑 and isn't done. Items marked 🛑 are blocked on the owner: never start them on a guess. If the person answered a 🛑 question, remove the 🛑 and that item becomes eligible.
3. **Do it properly:** new branch off `main`, root cause first, tests for what you change, all checks passing, one PR. For UI changes, include before/after screenshots in the PR.
4. **Update STATUS.md in the same PR:** move the item to "built", note anything new you found (bugs, gaps), and reorder section 7 if priorities changed.
5. **Finish every task with this report**, in plain, beginner-friendly language:

   ```
   ✅ Done: <what you built, 2-4 sentences, PR link>
   👀 Please check: <what to look at or test on the phone, if anything>
   🔧 Changes I'd suggest to this task: <follow-ups or things you'd do differently, or "none">
   ❓ Needs the owner: <any 🛑 decisions blocking upcoming items, each with options + your recommendation>
   ➡️ Next up: <the next task you'll do from section 7, and why>
   ```

6. **Then wait.** If the person replies "go", "continue", "next" or similar, start the "Next up" task. If they give feedback on the current task, apply it to the same PR first. Never merge a PR yourself, even if asked to "continue".

If every remaining item is 🛑, don't invent work: say so, list the open questions with recommendations, and wait.
