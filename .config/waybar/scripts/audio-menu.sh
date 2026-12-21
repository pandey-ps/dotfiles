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

# kind<TAB>target<TAB>profile<TAB>display ; fuzzel shows only column 4.
# Card profiles are only listed when the card has no sink/source yet, so
# HDMI can be switched on without duplicating existing outputs/inputs.
flat_list() {
  SINKS=$(pactl list sinks short 2>/dev/null | awk '{print $2}')
  SRCS=$(pactl list sources short 2>/dev/null | awk '$2 !~ /\.monitor$/{print $2}')

  pactl list sinks 2>/dev/null | awk -v cur="${CUR_SINK:-}" '
    /Name: /{n=$2}
    /Description: /{d=substr($0,index($0,$2)); gsub(/[Hh]igh [Dd]efinition [Aa]udio [Cc]ontroller ?/, "", d); gsub(/  +/, " ", d); mark=(n==cur)?"▶":" "; printf "sink\t%s\t\t%s output: %s\n", n, mark, tolower(d)}
  '
  pactl list sources 2>/dev/null | awk -v cur="${CUR_SRC:-}" '
    /Name: /{n=$2}
    /Description: /{d=substr($0,index($0,$2)); gsub(/[Hh]igh [Dd]efinition [Aa]udio [Cc]ontroller ?/, "", d); gsub(/  +/, " ", d); if (n ~ /\.monitor$/) next; mark=(n==cur)?"▶":" "; printf "source\t%s\t\t%s input: %s\n", n, mark, tolower(d)}
  '
  pactl list cards 2>/dev/null | awk -v sinks="$SINKS" -v srcs="$SRCS" '
    function has(name, list,   a,n,i) {
      n=split(list, a, "\n")
      for (i=1;i<=n;i++) if (a[i] != "" && index(a[i], name)) return 1
      return 0
    }
    function flush(   id, out_shown) {
      if (card == "") return
      id=card; sub(/^alsa_card\./, "", id)
      out_shown=0
      if (!has(id, sinks) && best_out != "") {
        printf "profile\t%s\t%s\t  output: %s\n", card, best_out, tolower(out_desc)
        out_shown=(best_out == best_in)
      }
      if (!has(id, srcs) && best_in != "" && !out_shown)
        printf "profile\t%s\t%s\t  input: %s\n", card, best_in, tolower(in_desc)
    }
    /^\tName: /{ flush(); card=$2; inprof=0; best_out=""; best_in=""; out_pri=-1; in_pri=-1; out_desc=""; in_desc=""; next }
    /^\tProfiles:/{ inprof=1; next }
    /^\tActive Profile: /{ inprof=0; next }
    inprof && /^\t\t/ {
      s=$0; sub(/^\t\t/, "", s)
      i=index(s, ": "); if (!i) next
      prof=substr(s,1,i-1); d=substr(s,i+2)
      if (d !~ /available: yes/) next
      if (prof == "off" || prof == "pro-audio") next
      sinks_n=0; srcs_n=0; pri=0
      if (match(d, /sinks: [0-9]+/))   { t=substr(d,RSTART,RLENGTH); sub(/sinks: /,"",t);   sinks_n=t+0 }
      if (match(d, /sources: [0-9]+/)) { t=substr(d,RSTART,RLENGTH); sub(/sources: /,"",t); srcs_n=t+0 }
      if (match(d, /priority: [0-9]+/)){ t=substr(d,RSTART,RLENGTH); sub(/priority: /,"",t); pri=t+0 }
      desc=d; sub(/ \(sinks:.*/, "", desc); sub(/ [Oo]utput$/, "", desc); sub(/ [Ii]nput$/, "", desc)
      if (sinks_n > 0 && pri > out_pri) { out_pri=pri; best_out=prof; out_desc=desc }
      if (srcs_n > 0 && pri > in_pri)   { in_pri=pri;  best_in=prof;  in_desc=desc }
    }
    END { flush() }
  '
  return 0
}

MENU="$(flat_list || true)"
if [ -z "${MENU:-}" ]; then
  MENU="info\t\t\t  no audio devices found"
  NO_DEVICES=1
fi
COUNT=$(printf '%s\n' "$MENU" | wc -l)
[ "$COUNT" -gt 12 ] && COUNT=12
[ "$COUNT" -lt 2 ] && COUNT=2

CHOICE=$(printf '%s\n' "$MENU" | fuzzel --dmenu --with-nth=4 --hide-prompt --lines="$COUNT") || exit 0
[ -z "${CHOICE:-}" ] && exit 0
[ "${NO_DEVICES:-0}" -eq 1 ] && exit 0

KIND=$(printf '%s' "$CHOICE" | cut -f1)
NAME=$(printf '%s' "$CHOICE" | cut -f2)
PROFILE=$(printf '%s' "$CHOICE" | cut -f3)

case "$KIND" in
  sink)
    [ -n "${NAME:-}" ] || exit 0
    pactl set-default-sink "$NAME" 2>/dev/null && move_all "$NAME" || notify "could not switch sink"
    ;;
  source)
    [ -n "${NAME:-}" ] || exit 0
    pactl set-default-source "$NAME" 2>/dev/null && move_all_sources "$NAME" || notify "could not switch source"
    ;;
  profile)
    [ -n "${NAME:-}" ] && [ -n "${PROFILE:-}" ] || exit 0
    if pactl set-card-profile "$NAME" "$PROFILE" 2>/dev/null; then
      sleep 1
      case "$PROFILE" in
        output:*)
          NEW=$(pactl list sinks short 2>/dev/null | awk -v c="$NAME" 'BEGIN{sub(/^alsa_card\./,"",c)} index($2,c){print $2; exit}')
          [ -n "${NEW:-}" ] && pactl set-default-sink "$NEW" 2>/dev/null && move_all "$NEW"
          ;;
      esac
      case "$PROFILE" in
        *input:*)
          NEW=$(pactl list sources short 2>/dev/null | awk -v c="$NAME" 'BEGIN{sub(/^alsa_card\./,"",c)} $2 !~ /\.monitor$/ && index($2,c){print $2; exit}')
          [ -n "${NEW:-}" ] && pactl set-default-source "$NEW" 2>/dev/null && move_all_sources "$NEW"
          ;;
      esac
    else
      notify "could not switch profile"
    fi
    ;;
esac
