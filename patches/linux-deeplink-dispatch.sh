#!/usr/bin/env bash

set -Eeuo pipefail

bundle="${1:?Uso: linux-deeplink-dispatch.sh <.webpack/main/index.js>}"

python3 - "$bundle" <<'PY'
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
source = path.read_text(encoding="utf-8", errors="surrogateescape")
queue_marker = "WISPR_LINUX_DEEPLINK_QUEUE"
warm_marker = "WISPR_LINUX_WARM_DEEPLINK"
if queue_marker in source and warm_marker in source:
    raise SystemExit(0)
if queue_marker in source or warm_marker in source:
    raise SystemExit("ERROR: incomplete Linux deep-link patch")


def substitute(pattern, replacement, label):
    global source
    source, count = re.subn(pattern, replacement, source)
    if count != 1:
        raise SystemExit(f"ERROR: expected one {label}, found {count}")


name = r"[\w$]{1,16}"
cold = (
    rf"(?P<before>/\*WISPR_LINUX_DEEPLINK\*/const (?P<url>{name})="
    rf"{name}\(process\.argv\.find\([^;]{{1,180}}\);(?P=url)&&)"
    rf"(?P<dispatcher>{name})\((?P=url)\)"
)
match = re.search(cold, source)
if not match:
    raise SystemExit("ERROR: missing cold-start deep-link dispatch")
dispatcher = match["dispatcher"]
substitute(
    cold,
    lambda match: f'{match["before"]}dispatchWisprFlowLinuxLink({dispatcher},{match["url"]})',
    "cold-start deep-link dispatch",
)

warm = (
    rf'(?P<before>\.app\.on\("second-instance",\({name},(?P<argv>{name})\)=>\{{'
    rf'.{{0,700}}?else\{{if\({name}\.{name})'
    rf'(?P<body>\)\{{const (?P<url>{name})={name}\((?P=argv)\.find\('
    rf'(?P<arg>{name})=>(?P=arg)\.startsWith\("wispr-flow:"\)[^;]{{1,140}};'
    rf'if\((?P=url)\)return void ){re.escape(dispatcher)}\((?P=url)\)'
)
substitute(
    warm,
    lambda match: (
        f'{match["before"]}||"linux"===process.platform/*{warm_marker}*/'
        f'{match["body"]}dispatchWisprFlowLinuxLink({dispatcher},{match["url"]})'
    ),
    "second-instance deep-link dispatch",
)

# Electron's ready event can fire before Wispr has built or loaded the Hub.
# Match Wispr's Hub state and use the load event for the actual window.
hub = list(re.finditer(
    rf'if\(!(?P<state>{name}\.RA\.hubWindow)\)return void {name}\(\)\.warn\('
    r'"Hub window not yet initialized, cannot show window for open app deeplink"\)',
    source,
))
if len(hub) != 1:
    raise SystemExit(f"ERROR: expected one deep-link Hub state check, found {len(hub)}")
hub_window = hub[0]["state"]
entry = (
    rf"(?P<before>\(\(\)=>\{{let {name};)"
    rf'(?=if\({name}=(?P<electron>{name})\.app\.setAsDefaultProtocolClient\("wispr-flow"\))'
)


def add_queue(match):
    app = f'{match["electron"]}.app'
    return match["before"] + f'''/*{queue_marker}*/
function dispatchWisprFlowLinuxLink(dispatch, url) {{
    if (process.platform !== "linux") return dispatch(url);
    const forward = () => dispatch(url);
    const hub = {hub_window};
    if (hub && !hub.isDestroyed()) {{
        if (hub.webContents.isLoadingMainFrame()) hub.webContents.once("did-finish-load", forward);
        else forward();
        return;
    }}
    const onWindowCreated = (_event, window) => {{
        window.webContents.once("did-finish-load", () => {{
            if ({hub_window} !== window) return;
            {app}.removeListener("browser-window-created", onWindowCreated);
            forward();
        }});
    }};
    {app}.on("browser-window-created", onWindowCreated);
}}
'''


substitute(entry, add_queue, "deep-link registration scope")

# Some older clients quit asynchronously. Current clients leave immediately
# when the lock is held, before running the initialization listeners.
early_exit = (
    rf'requestSingleInstanceLock\(\)\|\|\({name}\(\)\.warn\('
    r'"App is already running, exiting"\),process\.exit\(0\)\)'
)
early_exit_count = len(re.findall(early_exit, source))
if early_exit_count == 0:
    substitute(
        rf'(App is already running, quitting"\),void {name}\.app\.)quit\(\)',
        r'\1exit()',
        "synchronous single-instance exit",
    )
elif early_exit_count != 1:
    raise SystemExit(f"ERROR: expected one early single-instance exit, found {early_exit_count}")

path.write_text(source, encoding="utf-8", errors="surrogateescape")
print("Patched: Linux deep links wait for the Flow Hub")
PY

node --check "$bundle"
