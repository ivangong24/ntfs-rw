#!/bin/bash
# Check that every text of the app and every message of the `ntfsrw` command
# has a translation in each language. Run after changing any text:
#
#     tests/localization.sh
#
# Needs the Command Line Tools (swiftc, python3). Changes nothing.

set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d -t ntfsrw-l10n)
trap 'rm -rf "$WORK"' EXIT

# 1. the app: the compiler lists the texts it would look up
mkdir "$WORK/strings"
(cd "$WORK/strings" && swiftc -swift-version 5 -c -emit-localized-strings -emit-localized-strings-path "$WORK/strings" \
    "$HERE"/app/Sources/*.swift >/dev/null 2>"$WORK/swiftc.log") || { cat "$WORK/swiftc.log" >&2; exit 1; }
for d in "$HERE"/app/Resources/*.lproj; do
    [ "$(basename "$d")" = en.lproj ] && continue
    plutil -convert json -o "$WORK/$(basename "$d" .lproj).json" "$d/Localizable.strings"
done

# 2. the command: its catalogues as the sed scripts it uses
for f in "$HERE"/share/locale/*.txt; do
    "$HERE/tools/make-locale.sh" "$f" >"$WORK/$(basename "$f" .txt).sed"
done

python3 -I - "$HERE" "$WORK" <<'PY'
import glob, json, os, re, subprocess, sys
here, work = sys.argv[1], sys.argv[2]
bad = 0

keys = []
for f in sorted(glob.glob(work + '/strings/*.stringsdata')):
    for e in json.load(open(f)).get('tables', {}).get('Localizable', []):
        if e['key'] not in keys: keys.append(e['key'])
langs = sorted(os.path.basename(f)[:-5] for f in glob.glob(work + '/*.json'))
for lang in langs:
    table = json.load(open(f'{work}/{lang}.json'))
    missing = [k for k in keys if k not in table]
    unused = [k for k in table if k not in keys]
    wrong = [k for k in keys if k in table and
             sorted(re.findall(r'%(?:\d\$)?(lld|@|d|%)', k)) != sorted(re.findall(r'%(?:\d\$)?(lld|@|d|%)', table[k]))]
    print(f'app, {lang}: {len(keys)} texts, {len(missing)} missing, {len(unused)} no longer used, {len(wrong)} with different placeholders')
    for k in missing: print('   missing:', json.dumps(k, ensure_ascii=False))
    for k in unused: print('   not used:', json.dumps(k, ensure_ascii=False))
    for k in wrong: print('   placeholders differ:', json.dumps(k, ensure_ascii=False))
    bad += len(missing) + len(unused) + len(wrong)

# Messages of the command: the text after ok/warn/err/msg/notify/fail/tx, and the
# sentences in the tab-separated reports. Whatever the shell fills in becomes «N».
src = open(here + '/ntfsrw').read()
def shell_string(s, i):
    """s[i] is the opening quote of a double-quoted shell string: its text with «N» for each expansion, or None."""
    out, n, i = [], 0, i + 1
    while i < len(s):
        c = s[i]
        if c == '"': return ''.join(out)
        if c == '\\' and i + 1 < len(s): out.append(s[i + 1]); i += 2; continue
        if c == '$':
            n += 1; out.append(f'«{n}»')
            if s[i + 1] in '({':
                close = {'(': ')', '{': '}'}[s[i + 1]]; depth = 0; j = i + 1
                while j < len(s):
                    if s[j] == s[i + 1]: depth += 1
                    elif s[j] == close:
                        depth -= 1
                        if depth == 0: break
                    j += 1
                i = j + 1
            else:
                m = re.match(r'\$[A-Za-z_0-9]+', s[i:]); i += len(m.group(0)) if m else 1
            continue
        out.append(c); i += 1
    return None
messages = []
for m in re.finditer(r'(?<![A-Za-z_])(?:ok|warn|err|msg|notify|fail|tx) (?=")', src):
    text = shell_string(src, m.end())
    if text and not re.fullmatch(r'[«»\d\s*]*', text): messages.append(text)      # not: a bare "$name" or "$*"
for m in re.finditer(r"printf '((?:ok|warn|fail|[a-z]+\\t(?:ok|warn|fail))\\t[^']*)\\n'", src):
    fields = m.group(1).split('\\t')
    for text in (fields[2:] if fields[0] in ('ok', 'warn', 'fail') else fields[2:]):
        n = 0
        def hole(_):
            global n; n += 1; return f'«{n}»'
        text = re.sub(r'%s', hole, text)
        if text and text not in ('macFUSE', '«1»'): messages.append(text)
messages = list(dict.fromkeys(messages))
skip = {'«1»', '$text'}
for sed in sorted(glob.glob(work + '/*.sed')):
    lang = os.path.basename(sed)[:-4]
    out = subprocess.run(['sed', '-E', '-f', sed], input='\n'.join(messages) + '\n', capture_output=True,
                         text=True, env={'LC_ALL': 'C', 'PATH': '/usr/bin:/bin'}, encoding='utf-8').stdout.split('\n')
    same = [a for a, b in zip(messages, out) if a == b and a not in skip]
    lost = [a for a, b in zip(messages, out) if a != b and any(h not in b for h in re.findall(r'«\d»', a))]
    print(f'command, {lang}: {len(messages)} messages, {len(same)} not translated, {len(lost)} that lose a name or number')
    for a in same: print('   not translated:', a)
    for a in lost: print('   loses something:', a)
    bad += len(same) + len(lost)
sys.exit(1 if bad else 0)
PY
