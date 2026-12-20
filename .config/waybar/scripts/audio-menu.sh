#!/bin/sh
set -u

notify() {
  command -v notify-send >/dev/null 2>&1 && notify-send "Audio" "$1" 2>/dev/null || true
}

if ! command -v fuzzel >/dev/null 2>&1; then
  notify "fuzzel not installed"
  exit 1
fi
if ! command -v pactl >/dev/null 2>&1; then
  notify "pactl not installed"
  exit 1
fi

get_sink() { pactl get-default-sink 2>/dev/null || true; }
get_src()  { pactl get-default-source 2>/dev/null || true; }
CUR_SINK=$(get_sink || true)
CUR_SRC=$(get_src || true)

move_all() {
  pactl list sink-inputs short 2>/dev/null | awk '{print $1}' | while read -r i; do
    pactl move-sink-input "$i" "$1" 2>/dev/null || true
  done
}

move_all_sources() {
  pactl list source-outputs short 2>/dev/null | awk '{print $1}' | while read -r i; do
    pactl move-source-output "$i" "$1" 2>/dev/null || true
  done
}

# kind<TAB>name<TAB>display ; fuzzel shows only column 3.
flat_list() {
  pactl list sinks 2>/dev/null | awk -v cur="${CUR_SINK:-}" '
    /Name: /{n=$2}
    /Description: /{d=substr($0,index($0,$2)); mark=(n==cur)?"▶":" "; printf "sink\t%s\t%s output: %s\n", n, mark, tolower(d)}
  '
  pactl list sources 2>/dev/null | awk -v cur="${CUR_SRC:-}" '
    /Name: /{n=$2}
    /Description: /{d=substr($0,index($0,$2)); if (n ~ /\.monitor$/) next; mark=(n==cur)?"▶":" "; printf "source\t%s\t%s input: %s\n", n, mark, tolower(d)}
  '
  return 0
}

MENU="$(flat_list || true)"
if [ -z "${MENU:-}" ]; then
  MENU="info\t\t  no audio devices found"
  NO_DEVICES=1
fi
COUNT=$(printf '%s\n' "$MENU" | wc -l)
[ "$COUNT" -gt 12 ] && COUNT=12
[ "$COUNT" -lt 2 ] && COUNT=2

CHOICE=$(printf '%s\n' "$MENU" | fuzzel --dmenu --with-nth=3 --hide-prompt --lines="$COUNT") || exit 0
[ -z "${CHOICE:-}" ] && exit 0
[ "${NO_DEVICES:-0}" -eq 1 ] && exit 0

KIND=$(printf '%s' "$CHOICE" | cut -f1)
NAME=$(printf '%s' "$CHOICE" | cut -f2)
[ -n "${NAME:-}" ] || exit 0

case "$KIND" in
  sink)
    pactl set-default-sink "$NAME" 2>/dev/null && move_all "$NAME" || notify "could not switch sink"
    ;;
  source)
    pactl set-default-source "$NAME" 2>/dev/null && move_all_sources "$NAME" || notify "could not switch source"
    ;;
esac
