#!/bin/zsh
# Opens every settings tab, and every agent on the Agents tab, in this worktree's invisible preview,
# at the window's minimum size with the sidebar at its widest and again at 1440 wide, and fails if
# the app dies or stalls, the window grows, a page asks for a wider column than it has, or any
# control or accessible element is drawn outside the detail column.
#
#   make preview && ./Tools/settings-layout-probe.sh
#   ./Tools/settings-layout-probe.sh --record    write the sheet sizes measured as the expectation
#   ./Tools/settings-layout-probe.sh --pages sessions,general,agents/codex
#                                                open only those pages, at both sizes, and skip the
#                                                project window and the sheets
#
# Each page reports the main thread's CPU seconds while it was measured and the longest time the
# main thread left the watchdog unanswered.
#
# It then hosts every sheet and window that uses .settingsForm() outside the settings window, alone
# and with a page's column in its environment, and fails when one has no size of its own, draws
# outside itself, or measures differently from Tools/settings-layout-sheets.json, which holds the
# sizes measured before the margin fix: the ideal size always, and the minimum too where no column
# is in the environment, because inside a page the minimum width is 0 on purpose. Pictures of each
# are left in the evidence folder.
#
# A segmented picker of every agent once outgrew the column, and the form's margin, read back from
# the form's own width, grew with it pass after pass until AppKit aborted with "needs another Update
# Constraints pass". A release build dies with that exception; a debug build spins on the main thread
# instead, which the probe's watchdog reports as a stall.
#
# The preview never activates, its windows are drawn at alpha 0, and it is launched with
# UD_GATEWAY_SECRETS=memory so nothing it does reads or writes the login keychain.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f .build/preview/identity.env ] || {
  echo "No preview app in this worktree. Run make preview first." >&2
  exit 1
}
source "$PWD/Tools/guard.sh"
ud_read_preview_identity "$PWD/.build/preview/identity.env"
ud_refuse_unless_preview "$PWD"
app_path="${UD_PREVIEW[app_path]}"
app_name="${UD_PREVIEW[app_name]}"
[ -d "$app_path" ] || { echo "$app_path is missing. Run make preview again." >&2; exit 1; }
if [ -n "$(find Sources -type f -newer "$app_path/Contents/MacOS/UplinkDev" -print -quit)" ]; then
  echo "The preview app is older than the sources. Run make preview again." >&2
  exit 1
fi

record=0
pages=""
while [ $# -gt 0 ]; do
  case "$1" in
    --record) record=1 ;;
    --pages) pages="${2:?--pages needs a comma separated list}"; shift ;;
    *) echo "Unknown option $1" >&2; exit 64 ;;
  esac
  shift
done
probe_root="$(mktemp -d "${TMPDIR:-/tmp}/uplinkdev-settings-layout.XXXXXX")"
mkdir -p "$probe_root/sheets"

python3 - "$app_path" "$app_name" "$probe_root" "$PWD" "$record" "$pages" <<'PY'
import json
import pathlib
import subprocess
import sys
import time

app, name, root, repo, record, only = sys.argv[1:]
binary = pathlib.Path(app, 'Contents/MacOS/UplinkDev')
if b'settings-layout' not in binary.read_bytes():
    raise SystemExit('The preview app predates this probe. Run make preview again.')
report = pathlib.Path(root, 'report.json')
scenario = str(pathlib.Path(repo, 'Tools/scenarios/agent-settings.json'))
reports = pathlib.Path.home() / 'Library/Logs/DiagnosticReports'
started = time.time()
try:
    subprocess.run(
        ['open', '-g', '-n', '-W', '-a', app,
         '--env', 'UD_GATEWAY_SECRETS=memory',
         '--stdout', f'{root}/probe.out', '--stderr', f'{root}/probe.log',
         '--args', '--settings-layout-probe', str(report),
         '--settings-layout-captures', f'{root}/sheets',
         '--scenario', scenario, '--window-hidden']
        + (['--settings-layout-pages', only] if only else []),
        timeout=900, check=False,
    )
except subprocess.TimeoutExpired:
    subprocess.run(['pkill', '-f', str(binary)], check=False)

text = report.read_text() if report.exists() else ''
result = json.loads(text) if text else {}
for page in result.get('pages', []):
    print('{page:<34} window {window:>6.0f}  detail {detail:>6.0f}  asks {minimum:>6.0f}  measured {measured:>4}  outside {outside}  main {main:>6.2f}s  held {held:>6.2f}s'.format(
        page=page.get('page', '?'), window=page.get('window', 0), detail=page.get('detail', 0),
        minimum=page.get('detailMinimum', 0), measured=page.get('measured', 0),
        outside=page.get('overflowing', 0), main=page.get('mainThreadSeconds', 0),
        held=page.get('longestUnansweredSeconds', 0)))
for failure in result.get('failures', []):
    print(f'FAIL {failure}')

expectations = pathlib.Path(repo, 'Tools/settings-layout-sheets.json')
sheets = {
    f"{page['sheet']}|{page.get('column')}": {key: round(page[key]) for key in ('idealWidth', 'idealHeight', 'minimumWidth', 'minimumHeight')}
    for page in result.get('pages', []) if 'sheet' in page
}
follows_this_mac = {'computer-use': {'idealHeight'}}
for key, sizes in sheets.items():
    for field in follows_this_mac.get(key.split('|')[0], ()):
        sizes[field] = None
differ = []
if only:
    pass
elif record == '1' and sheets:
    expectations.write_text(json.dumps(sheets, indent=2, sort_keys=True) + '\n')
    print(f'recorded {len(sheets)} sheet sizes in {expectations}')
elif expectations.exists() and sheets:
    expected = json.loads(expectations.read_text())
    for key, wanted in sorted(expected.items()):
        got = sheets.get(key)
        if got is None:
            differ.append(f'{key}: not measured')
            continue
        for field, value in wanted.items():
            checked = key.endswith('|None') or field.startswith('ideal')
            if checked and value is not None and got[field] is not None and abs(got[field] - value) > 1:
                differ.append(f'{key}: {field} {got[field]}, expected {value}')
    for line in differ:
        print(f'FAIL sheet size {line}')

crashes = sorted(
    (p for p in reports.glob(f'{name}*.ips') if p.stat().st_mtime >= started),
    key=lambda p: p.stat().st_mtime,
)
for crash in crashes:
    body = crash.read_text(errors='replace')
    print(f'the preview crashed: {crash}')
    for line in body.splitlines():
        if '"exception"' in line or 'NSInternalInconsistency' in line or 'Update Constraints' in line:
            print('   ', line.strip()[:400])

if not result:
    log = pathlib.Path(root, 'probe.log')
    print(log.read_text()[-4000:] if log.exists() else 'the probe wrote no report and no log')
if crashes or differ or not result.get('finished') or not result.get('passed'):
    where = result.get('stalled') or result.get('last') or ('the sheets' if result.get('finished') else 'before the first page')
    raise SystemExit(f'the settings layout probe failed at {where}; evidence: {root}')
print(f'{len(result["pages"])} pages and sheets fit. Probe evidence: {root}')
PY
