#!/bin/sh
set -u

notify() {
  command -v notify-send >/dev/null 2>&1 && notify-send "Display" "$1" 2>/dev/null || true
}

if ! command -v fuzzel >/dev/null 2>&1; then
  notify "fuzzel not installed"
  exit 1
fi

if ! command -v hyprctl >/dev/null 2>&1; then
  notify "hyprctl not found"
  exit 1
fi
MON_INFO=$(hyprctl monitors all 2>/dev/null || true)
MONS=$(printf '%s\n' "$MON_INFO" | awk '/^Monitor / && $2 != "FALLBACK" {print $2}')
if [ -z "${MONS:-}" ]; then
  notify "no monitors reported by hyprctl"
  exit 1
fi
ACTIVE=$(printf '%s\n' "$MON_INFO" | awk '/^Monitor /{m=$2} /disabled: false/ && m != "FALLBACK" {print m}')
INTERNAL_RE="^(eDP|LVDS|DSI)"
INT_ON=$(printf '%s\n' "$ACTIVE" | grep -E "$INTERNAL_RE" | head -1 || true)
EXT_ON=$(printf '%s\n' "$ACTIVE" | grep -v -E "$INTERNAL_RE" | head -1 || true)
case "${INT_ON:+i}${EXT_ON:+e}" in
  ie) cur_layout="auto" ;;
  i)  cur_layout="laptop" ;;
  e)  cur_layout="external" ;;
  *)  cur_layout="" ;;
esac
MENU=""
for item in "auto (all on, best res)" "laptop only" "external only" "arrange (gui)"; do
  key=$(echo "$item" | cut -d' ' -f1 | tr 'A-Z' 'a-z')
  if [ -n "$cur_layout" ] && [ "$key" = "$cur_layout" ]; then MENU="${MENU}▶ $item
"
  else MENU="${MENU}  $item
"
  fi
done
CHOICE=$(printf '%s' "$MENU" | fuzzel --dmenu --hide-prompt --lines=4) || exit 0
[ -z "${CHOICE:-}" ] && exit 0
CHOICE=$(echo "$CHOICE" | tr 'A-Z' 'a-z' | sed 's/^▶ *//; s/^ *//')
INTERNAL=$(printf '%s\n' "$MONS" | grep -E "$INTERNAL_RE" | head -1 || true)
EXTERNALS=$(printf '%s\n' "$MONS" | grep -v -E "$INTERNAL_RE" || true)
EXT1=$(printf '%s\n' "$EXTERNALS" | head -1)
active_ws_on() {
  hyprctl monitors all 2>/dev/null | awk -v m="Monitor $1" 'index($0,m)==1{f=1;next} /^Monitor /{f=0} f && /active workspace:/{print $3; exit}'
}
ws_has_windows() {
  hyprctl workspaces 2>/dev/null | awk -v w="$1" '$1=="workspace" && $2==w{f=1;next} /^workspace /{f=0} f && $1=="windows:"{print ($2+0>0)?1:0; exit}'
}
mon_disabled() {
  hyprctl monitors all 2>/dev/null | awk -v m="Monitor $1" 'index($0,m)==1{f=1;next} /^Monitor /{f=0} f && /disabled:/{print ($2=="true")?1:0; exit}'
}
CARRY=""
FOCUS_MON=""
apply_mon() {
  out=$1; shift
  hyprctl eval "hl.monitor({output=\"$out\", $*})" >/dev/null 2>&1 || notify "failed to configure $out"
}
wait_enabled() {
  [ -n "${1:-}" ] || return 1
  i=0
  while [ "$(mon_disabled "$1")" != "0" ]; do
    i=$((i + 1))
    [ "$i" -ge 30 ] && return 1
    sleep 0.1
  done
}
enable_mon() {
  [ -n "${1:-}" ] || return 1
  apply_mon "$1" "mode=\"preferred\", position=\"${2:-auto}\", scale=1, disabled=false"
  wait_enabled "$1" || { notify "failed to enable $1"; return 1; }
}
ensure_mon() {
  [ -n "${1:-}" ] || return 0
  [ "$(mon_disabled "$1")" = "1" ] || return 0
  enable_mon "$1" "${2:-auto}"
}
disable_mon() {
  [ -n "${1:-}" ] || return 0
  hyprctl eval "hl.monitor({output=\"$1\", disabled=true})" >/dev/null 2>&1 || notify "failed to disable $1"
}
CHOICE1=$(echo "$CHOICE" | cut -d' ' -f1)
case "$CHOICE1" in
  auto)
    for out in $MONS; do ensure_mon "$out"; done
    ;;
  laptop)
    if [ -z "${INTERNAL:-}" ]; then
      notify "no internal monitor found"
      exit 0
    fi
    CARRY=""
    [ -n "${EXT1:-}" ] && CARRY=$(active_ws_on "$EXT1")
    FOCUS_MON="$INTERNAL"
    if [ "$(mon_disabled "$INTERNAL")" != "0" ] && ! enable_mon "$INTERNAL" "auto-right"; then
      exit 1
    fi
    for out in $EXTERNALS; do
      [ "$(mon_disabled "$out")" = "0" ] && disable_mon "$out"
    done
    apply_mon "$INTERNAL" "mode=\"preferred\", position=\"0x0\", scale=1, disabled=false"
    ;;
  external)
    if [ -z "${EXT1:-}" ]; then
      notify "no external monitor found"
      exit 0
    fi
    CARRY=""
    [ -n "${INTERNAL:-}" ] && CARRY=$(active_ws_on "$INTERNAL")
    FOCUS_MON="$EXT1"
    if [ "$(mon_disabled "$EXT1")" != "0" ] && ! enable_mon "$EXT1" "auto-right"; then
      exit 1
    fi
    [ -n "${INTERNAL:-}" ] && [ "$(mon_disabled "$INTERNAL")" = "0" ] && disable_mon "$INTERNAL"
    apply_mon "$EXT1" "mode=\"preferred\", position=\"0x0\", scale=1, disabled=false"
    for out in $EXTERNALS; do [ "$out" != "$EXT1" ] && ensure_mon "$out" "auto-right"; done
    ;;
  arrange)
    if command -v wdisplays >/dev/null 2>&1; then
      hyprctl dispatch 'hl.dsp.exec_cmd("wdisplays")' >/dev/null 2>&1 || wdisplays >/dev/null 2>&1 &
    else
      notify "wdisplays not installed"
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
sleep 1
# waybar self-reconfigures on monitor hotplug; supervisor in hyprland.lua owns the process
# hyprpaper likewise supervised; it paints newly-enabled outputs itself
case "$CARRY" in ''|*[!0-9]*) CARRY="" ;; esac
[ -z "$CARRY" ] || [ "$(ws_has_windows "$CARRY")" = "1" ] || CARRY=""
[ -n "$FOCUS_MON" ] && hyprctl dispatch "hl.dsp.focus({monitor=\"$FOCUS_MON\"})" >/dev/null 2>&1 || true
if [ -z "$CARRY" ]; then
  ACT=$(hyprctl activeworkspace 2>/dev/null | awk '/workspace ID/{print $3; exit}')
  case "$ACT" in ''|*[!0-9]*) ACT="" ;; esac
  [ "$(ws_has_windows "$ACT")" = "1" ] || CARRY=$(hyprctl workspaces 2>/dev/null | awk '/^workspace /{id=$2} $1=="windows:" && $2+0>0{print id; exit}')
fi
[ -n "$CARRY" ] && hyprctl dispatch "hl.dsp.focus({workspace=$CARRY})" >/dev/null 2>&1 || true
