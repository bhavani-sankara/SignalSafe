from pathlib import Path
import os, sys, traceback, datetime
repo = Path(__file__).resolve().parents[1]
os.chdir(repo)
sys.path[:0] = [str(repo/'tool'), str(repo/'build/trai/deps')]
(repo/'data/india/dashboard').mkdir(parents=True, exist_ok=True)
with (repo/'data/india/dashboard/wake.log').open('a') as log:
    try:
        import live_dashboard as dashboard
        from regional import start
        before = dashboard.workers()
        if 'live_dashboard' in before:
            dashboard.start_collection()
            result = 'Checked workers, launched: ' + str(sorted(dashboard.workers() - before))
        else:
            result = 'Started dashboard PID ' + str(start('live_dashboard', [], dashboard.BASE/'data/india/dashboard'))
        print(datetime.datetime.now(), result, file=log)
    except Exception:
        traceback.print_exc(file=log)
        raise
