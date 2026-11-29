#!/usr/bin/env bash

set -Eeuo pipefail

bundle="${1:-}"
[[ -f $bundle ]] || { printf 'Uso: %s <.webpack/main/index.js>\n' "$0" >&2; exit 2; }

python3 - "$bundle" <<'PY'
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
source = path.read_text(encoding="utf-8", errors="surrogateescape")
markers = {
    "show": "HIDE_STATUS_WINDOW_SHOW",
    "recover": "HIDE_STATUS_WINDOW_DICTATION",
    "start": "LOCAL_START_SOUND",
    "stop": "LOCAL_STOP_SOUND",
    "size": "COMPACT_STATUS_WINDOW",
    "hide": "TRANSIENT_STATUS_HIDE",
    "zoom": "STATUS_ZOOM",
    "position": "STATUS_GEOMETRY",
    "click": "STATUS_INTERACTIVE",
    "hit": "STATUS_HITTEST",
    "tour": "STATUS_TOUR",
}
markers = {key: f"/*WISPR_LINUX_{value}*/" for key, value in markers.items()}
present = [marker in source for marker in markers.values()]
if all(present):
    print("Already patched: Flow Status Indicator and dictation sounds")
    raise SystemExit(0)
if any(present):
    raise SystemExit("ERROR: incomplete Flow Status Indicator patch detected")


def find(pattern, label, expected=1):
    matches = list(re.finditer(pattern, source))
    if len(matches) != expected:
        raise SystemExit(f"ERROR: expected {expected} {label} site(s), found {len(matches)}")
    return matches


def replace(match, replacement):
    global source
    source = source[:match.start()] + replacement + source[match.end():]


# Read minified identifiers back from the surrounding calls. The same local
# variables must be used for the sound, status transition and window patches.
name = r"[\w$]{1,16}"
state = rf"{name}\.RA"
start, = find(
    rf"(?P<send>\(0,{name}\.Bn\))\((?P<state>{state})\.hubWindow,"
    rf"(?P<events>{name})\.kH\.AudioStart,\{{[^{{}}]+\}}\),"
    rf"\(0,{name}\.ui\)\(!0\)\}}\)\(e\),[^;]{{0,100}}?"
    rf"(?P<set_status>{name})\((?P<statuses>{name}\._W)\.Listening\),"
    r"(?P=state)\.extensionSystem\?\.broadcastDictationStart\(\),",
    "dictation start",
)
app = start["state"]
statuses = start["statuses"]
sound = f'{start["send"]}({app}.hubWindow,{start["events"]}.Y6.PlayDictation'
transient = '"1"===process.env.WISPR_FLOW_TRANSIENT_STATUS_WINDOW'
hidden = '"1"===process.env.WISPR_FLOW_HIDE_STATUS_WINDOW'
clickable = '"1"!==process.env.WISPR_FLOW_STATUS_CLICKABLE'
replace(
    start,
    start[0] + f'{transient}&&{app}.statusWindow?.showInactive(),{markers["start"]}'
    f'{app}.prefs?.user.enableSounds&&{sound}StartSound),',
)
stop, = find(
    re.escape(f'{start["set_status"]}({statuses}.Stopping)') + r"(?P<join>[,;])",
    "dictation stop",
)
replace(
    stop,
    stop[0] + f'{markers["stop"]}{app}.prefs?.user.enableSounds&&{sound}StopSound)'
    + stop["join"],
)

show, = find(
    rf"(?P<window>{name})\.showInactive\(\),[^{{}};]{{0,150}}?"
    rf'(?P<logger>{name})\(\)\.info\("Showing status window"\)',
    "status window show",
)
replace(
    show,
    f'({markers["show"]}{hidden}?({show["window"]}.hide(),'
    f'{show["logger"]}().info("Linux: Flow Status Indicator kept hidden")):({show[0]}))',
)
recover, = find(
    rf"(?P<head>{name}=\(e=[^)]+\)=>\{{)"
    rf"(?P<body>const (?P<window>{name})=(?P<state>{state})\.statusWindow;"
    rf"if\(!(?P=window)\|\|(?P=window)\.isDestroyed\(\)\)return "
    rf'{name}\(\)\.error\("Status window is not available or destroyed\. Recreating\."\))',
    "dictation status window recovery",
)
window = recover["window"]
replace(
    recover,
    recover["head"] + f'if({markers["recover"]}{hidden}&&!({transient}))'
    f'{{const {window}={recover["state"]}.statusWindow;'
    f'{window}&&!{window}.isDestroyed()&&{window}.hide();return}}' + recover["body"],
)
hide, = find(
    rf"(?P<status>{name}\.ZZ)\.status=e,"
    rf"(?:e==={name}\._W\.Dismissed&&\((?P=status)\.wasDismissed=!0\),)?"
    r"(?P=status)\.statusLastUpdatedTime=Date\.now\(\);",
    "dictation terminal status",
)
replace(
    hide,
    hide[0][:-1] + f',{markers["hide"]}{transient}&&'
    f'[{statuses}.Idle,{statuses}.Error,{statuses}.Dismissed].includes(e)&&'
    f'{app}.statusWindow?.hide();',
)

zoom = 'process.env.WISPR_FLOW_STATUS_ZOOM'
zoom_factor = f'({zoom}?parseFloat({zoom}):1.45)'
compact = '"1"===process.env.WISPR_FLOW_COMPACT_STATUS_WINDOW'
sizes = (
    rf"(?P<display>{name})\.tD,(?P=display)\.H8,"
    rf"(?P<height>\d+|{name}\.(?:R1|Mj\.height)),"
    rf"(?P<anchor>{name}(?:\.(?:Du|Qj))?),"
    rf"(?P<width>\d+|{name}\.(?:yM|Mj\.width))(?=\))"
)
size_matches = list(re.finditer(sizes, source))
# Since 1.6.1655, normal and meeting surfaces use separate size presets.
expected_sizes = 2 if any("." in match["height"] for match in size_matches) else 1
if len(size_matches) != expected_sizes:
    raise SystemExit(
        f"ERROR: expected {expected_sizes} status size preset(s), found {len(size_matches)}"
    )
for match in reversed(size_matches):
    height = match["height"]
    width = match["width"]
    height_env = "process.env.WISPR_FLOW_STATUS_H"
    width_env = "process.env.WISPR_FLOW_STATUS_W"
    height = f"{compact}?96:({height_env}?+{height_env}:Math.round({height}*{zoom_factor}))"
    width = f'{markers["size"]}{compact}?180:({width_env}?+{width_env}:Math.round({width}*{zoom_factor}))'
    replace(match, f'{match["display"]}.tD,{match["display"]}.H8,{height},{match["anchor"]},{width}')

prefs, = find(
    rf'webPreferences:\{{\.\.\.{name}\.g,preload:require\("path"\)\.resolve\(__dirname,'
    r'"\.\./renderer","status","preload\.js"\),backgroundThrottling:!1\}',
    "status webPreferences",
)
replace(
    prefs,
    prefs[0][:-1] + f',{markers["zoom"]}zoomFactor:{zoom}?parseFloat({zoom}):({compact}?1:1.45)}}',
)
position, = find(
    rf"return\{{x:{name}\+\({name}-(?P<width>{name})\)/2,"
    rf"y:(?P<top>{name})\+(?P<screen_height>{name})-(?P<height>{name}),"
    r"width:(?P=width),height:(?P=height)\}",
    "status geometry",
)
replace(
    position,
    position[0][:-1] + f',...({markers["position"]}{transient}&&!({compact})?'
    f'{{y:Math.round({position["top"]}+{position["screen_height"]}*'
    f'parseFloat(process.env.WISPR_FLOW_STATUS_Y||"0.83")-{position["height"]}/2)}}:{{}})}}',
)

ignore = r"\.setIgnoreMouseEvents\(!0,\{forward:!0\}\)"
create, = find(
    r'(?P<load>"status","index\.html"\)\}\x60\),)'
    rf'(?P<window>{name})\.setAlwaysOnTop\(!0,"screen-saver"\),'
    rf"(?P<win_branch>{name}\.H8\?{name}\.replaceWindow\((?P=window)\):)?"
    rf"(?P<hide>(?P=window){ignore}),(?P<tail>{name}\.tD&&(?P=window)\.setVisibleOnAllWorkspaces)",
    "status ignore-mouse",
)
replace(
    create,
    f'{create["load"]}{create["window"]}.setAlwaysOnTop(!0,"screen-saver"),{create["win_branch"] or ""}'
    f'({markers["click"]}{clickable}&&{create["hide"]}),{create["tail"]}',
)
ipc, = find(
    rf"\.EnableMouseEvents,!1,e=>\{{{name}\|\|\(e\?{name}\({state}\.statusWindow\):"
    rf"(?P<hide>{name}\(\)\?{ignore}),",
    "status EnableMouseEvents",
)
replace(ipc, ipc[0].replace(ipc["hide"], f'({clickable}&&{ipc["hide"]})', 1))

hit, = find(
    rf"(?P<head>{name}=\(t,n\)=>\{{{name}\(\)&&{name}===n&&!(?P<window>{name})\.isDestroyed\(\)&&)"
    rf"(?:(?P<direct>(?P=window)\.setIgnoreMouseEvents\(t,\{{forward:!0\}}\))|"
    rf"\((?P<update>{name}=!t,)?(?P<toggle>t\?(?P=window){ignore}:"
    rf"(?P=window)\.setIgnoreMouseEvents\(!1\))\))\}}",
    "status alpha hit-test",
)
toggle = hit["direct"] or f'({hit["update"] or ""}{hit["toggle"]})'
hit_body = f'(!t||{clickable})&&{toggle}'
replace(hit, f'{hit["head"]}{markers["hit"]}{hit_body}}}')

tour, = find(
    rf"(?P<win_branch>(?P<win>{name}\.H8)\?(?P<win_hide>{name}\(\)\?{ignore}):)?"
    rf"(?P<window>{state}\.statusWindow)&&!(?P=window)\.isDestroyed\(\)&&(?P<hide>(?P=window){ignore})"
    rf'(?=,{name}\(\)\.info\("\[Status\] Alpha hit-test poll suspended for feature tour"\))',
    "status feature-tour suspend",
)
win_hide = f'{tour["win"]}?({clickable}&&{tour["win_hide"]}):' if tour["win_branch"] else ""
replace(
    tour,
    win_hide + f'{tour["window"]}&&!{tour["window"]}.isDestroyed()&&'
    f'{markers["tour"]}{clickable}&&{tour["hide"]}',
)

path.write_text(source, encoding="utf-8", errors="surrogateescape")
print("Patched: Flow Status Indicator and dictation sounds")
PY

node --check "$bundle"
