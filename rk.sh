#!/usr/bin/env bash
# RESOLVER KEEPER
# Menu para maglagay ng Nameserver (NS) at Resolver, walang limit.
# Kada 5 segundo, tine-test at binubuhay ang lahat ng resolver.
# Gumagana sa Termux at sa Ubuntu/Debian VPS.

CONF="${RK_DIR:-$HOME/.resolver-keeper}"
NS_FILE="$CONF/ns.list"
RS_FILE="$CONF/resolvers.list"
ALIVE_FILE="$CONF/alive.txt"
STATUS="$CONF/status.txt"
PIDF="$CONF/daemon.pid"
INTERVAL=5
DIG_TIMEOUT=2
MAXJOBS=30
SELF="$(readlink -f "$0" 2>/dev/null || echo "$0")"

G=$'\033[32m'; R=$'\033[31m'; Y=$'\033[33m'; B=$'\033[1m'; N=$'\033[0m'

mkdir -p "$CONF"; touch "$NS_FILE" "$RS_FILE"
declare -A FAILS
NSL=(); RSL=()
STOP=0

pause() { read -rp "Enter para magpatuloy..." _; }
msg() { echo -e "$1"; pause; }

need_dig() {
  command -v dig >/dev/null 2>&1 && return 0
  echo "Ini-install ang dig (dnsutils)..."
  local sudo=""
  if [ "$(id -u)" != 0 ] && command -v sudo >/dev/null 2>&1; then sudo=sudo; fi
  if command -v pkg >/dev/null 2>&1; then pkg install -y dnsutils
  elif command -v apt-get >/dev/null 2>&1; then $sudo apt-get update -y; $sudo apt-get install -y dnsutils
  elif command -v dnf >/dev/null 2>&1; then $sudo dnf install -y bind-utils
  elif command -v yum >/dev/null 2>&1; then $sudo yum install -y bind-utils
  fi
  command -v dig >/dev/null 2>&1 || { echo "Hindi ma-install ang dig. I-install mo mano-mano ang dnsutils."; exit 1; }
}

install_cmd() {
  [ -f "$SELF" ] || return 0
  local d=""
  if [ -n "$PREFIX" ] && [ -d "$PREFIX/bin" ]; then d="$PREFIX/bin"
  elif [ -w /usr/local/bin ]; then d="/usr/local/bin"
  else return 0; fi
  if [ "$SELF" != "$d/rk" ]; then cp "$SELF" "$d/rk" 2>/dev/null && chmod +x "$d/rk"; fi
  # "menu" din ang command, pero hindi papatungan ang ibang "menu" (hal. ng MYSCRIPT sa VPS)
  local m; m="$(type -P menu 2>/dev/null)"
  if [ -z "$m" ] || grep -q 'RESOLVER KEEPER' "$m" 2>/dev/null; then
    cp "$d/rk" "$d/menu" 2>/dev/null && chmod +x "$d/menu"
  fi
}

load_lists() {
  mapfile -t NSL < <(grep -v '^[[:space:]]*$' "$NS_FILE")
  mapfile -t RSL < <(grep -v '^[[:space:]]*$' "$RS_FILE")
}

valid_ip() {
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && return 0
  [[ "$1" == *:* && "$1" =~ ^[0-9a-f:.]+$ ]] && return 0
  return 1
}
valid_ns() { [[ "$1" =~ ^[a-z0-9][a-z0-9.-]*\.[a-z]{2,}$ ]]; }

ADDED=0; DUP=0; BAD=()
add_token() { # $1=file $2=validator $3=token
  local tok="${3,,}"
  [ -z "$tok" ] && return
  if "$2" "$tok"; then
    if grep -qxF "$tok" "$1"; then DUP=$((DUP+1))
    else echo "$tok" >> "$1"; ADDED=$((ADDED+1)); fi
  else BAD+=("$tok"); fi
}
report_add() {
  echo -e "${G}Nadagdag: $ADDED${N}  Doble: $DUP  Mali: ${#BAD[@]}"
  [ ${#BAD[@]} -gt 0 ] && echo "Maling format: ${BAD[*]}"
  pause
}

add_items() { # $1=file $2=validator $3=paalala
  ADDED=0; DUP=0; BAD=()
  echo "$3"
  echo "(Pwedeng marami, pagitan ng space o comma, o i-paste ang buong listahan."
  echo " Walang limit. Blangkong Enter kapag tapos na.)"
  local line tok
  while true; do
    read -rp "> " line
    [ -z "$line" ] && break
    for tok in ${line//,/ }; do add_token "$1" "$2" "$tok"; done
  done
  report_add
}

import_file() {
  ADDED=0; DUP=0; BAD=()
  read -rp "Path ng file (isang resolver bawat linya): " p
  p="${p/#\~/$HOME}"
  [ -f "$p" ] || { msg "Walang file na '$p'"; return; }
  local tok
  for tok in $(tr ',\r' '\n\n' < "$p"); do add_token "$RS_FILE" valid_ip "$tok"; done
  report_add
}

show_lists() {
  load_lists
  echo "${B}Nameserver (NS): ${#NSL[@]}${N}"
  local i=1 x
  for x in "${NSL[@]}"; do echo " $i) $x"; i=$((i+1)); done
  echo
  echo "${B}Resolver: ${#RSL[@]}${N}"
  i=1
  for x in "${RSL[@]}"; do echo " $i) $x"; i=$((i+1)); done
}

remove_items() {
  echo "1) Magtanggal ng NS"
  echo "2) Magtanggal ng Resolver"
  read -rp "Piliin: " c
  local f
  case "$c" in 1) f="$NS_FILE";; 2) f="$RS_FILE";; *) return;; esac
  local i=1 x
  while IFS= read -r x; do [ -n "$x" ] && { echo " $i) $x"; }; i=$((i+1)); done < "$f"
  read -rp "Numero (hal. 3 o 1,4,5) o 'all': " sel
  if [ "$sel" = "all" ]; then : > "$f"; msg "Nabura lahat."; return; fi
  sel="$(echo "$sel" | tr ' ' ',')"
  awk -v s=",$sel," 'index(s, "," NR ",")==0' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  msg "Tapos."
}

# --- Test ng isang resolver: sumasagot ba, at nare-resolve ba ang NS mo ---
# $2 = file kung saan isusulat ang detalye kada NS (✓ / ✗)
check_one() {
  local r="$1" det="$2" ok=0 res=0 tot=0 best=9999 out ms name ns why="" ip="" ans t got dead=0
  local -a targets
  : > "$det"
  if [ ${#NSL[@]} -eq 0 ]; then targets=("google.com"); else targets=("${NSL[@]}"); fi
  for ns in "${targets[@]}"; do
    tot=$((tot+1))
    if [ $dead -eq 1 ]; then echo "${R}✗${N} $ns (timeout)" >> "$det"; continue; fi
    if [ ${#NSL[@]} -eq 0 ]; then name="$ns"; else name="$RANDOM$RANDOM.$ns"; fi
    out=$(dig @"$r" "$name" A +time=$DIG_TIMEOUT +tries=1 +noall +comments +stats 2>&1)
    if grep -qE 'status: (NOERROR|NXDOMAIN)' <<<"$out"; then
      ok=$((ok+1))
      ms=$(grep -o 'Query time: [0-9]*' <<<"$out" | grep -o '[0-9]*$'); ms=${ms:-0}
      (( ms < best )) && best=$ms
      echo "${G}✓${N} $ns ${ms}ms" >> "$det"
      continue
    fi
    why=$(grep -o 'status: [A-Z]*' <<<"$out" | head -1 | cut -d' ' -f2)
    why=${why:-timeout}
    got=0
    # Tahimik ang probe (hal. naka-VPN): tingnan kung nare-resolve ng resolver ang mismong NS mo
    if [ ${#NSL[@]} -gt 0 ]; then
      for t in A NS; do
        out=$(dig @"$r" "$ns" "$t" +time=$DIG_TIMEOUT +tries=1 +noall +answer +comments +stats 2>&1)
        ans=$(grep -E 'IN[[:space:]]+(A|AAAA|NS|CNAME)[[:space:]]' <<<"$out" | grep -v '^;' | head -1 | awk '{print $NF}')
        if [ -n "$ans" ]; then
          res=$((res+1)); got=1; [ -z "$ip" ] && ip="$ans"
          ms=$(grep -o 'Query time: [0-9]*' <<<"$out" | grep -o '[0-9]*$'); ms=${ms:-0}
          (( ms < best )) && best=$ms
          echo "${G}✓${N} $ns → $ans ${ms}ms" >> "$det"
          break
        fi
        if grep -qE 'timed out|no servers|communications error' <<<"$out"; then
          [ "$why" = "timeout" ] && dead=1
          break
        fi
      done
    fi
    [ $got -eq 0 ] && echo "${R}✗${N} $ns ($why)" >> "$det"
  done
  if (( ok == 0 && res == 0 )); then
    # Walang sagot ang NS: subukan kung buhay pa ang mismong resolver
    out=$(dig @"$r" google.com A +time=$DIG_TIMEOUT +tries=1 +noall +comments +stats 2>&1)
    if grep -q 'status: NOERROR' <<<"$out"; then
      ms=$(grep -o 'Query time: [0-9]*' <<<"$out" | grep -o '[0-9]*$')
      echo "0 0 $tot ${ms:-0} silent -"; return
    fi
  fi
  (( best == 9999 )) && best=0
  echo "$ok $res $tot $best ${why:-ok} ${ip:--}"
}

# --- Isang ikot: test lahat, isulat ang status at alive list ---
cycle() {
  load_lists
  local tmp; tmp=$(mktemp -d)
  local i=0 r
  local -a pids=()
  ( if dig -6 +short +time=2 +tries=1 @2001:4860:4860::8888 google.com AAAA 2>/dev/null | grep -v '^;' | grep -q .; then echo ok; else echo no; fi > "$tmp/v6" ) &
  pids+=($!)
  for r in "${RSL[@]}"; do
    while (( $(jobs -rp | wc -l) >= MAXJOBS )); do sleep 0.1; done
    check_one "$r" "$tmp/$i.d" > "$tmp/$i" &
    pids+=($!)
    i=$((i+1))
  done
  wait "${pids[@]}" 2>/dev/null
  local lines="" alive="" up=0 down=0 ok res tot ms why ip mark st t d
  i=0
  for r in "${RSL[@]}"; do
    ok=0; res=0; tot=0; ms=0; why=""; ip="-"
    read -r ok res tot ms why ip < "$tmp/$i" 2>/dev/null
    if [ "${ok:-0}" -gt 0 ]; then
      FAILS[$r]=0; up=$((up+1)); mark="${G}●${N}"; st="${ok}/${tot} ${ms}ms"
      alive+="$r"$'\n'
    elif [ "${res:-0}" -gt 0 ]; then
      FAILS[$r]=0; up=$((up+1)); mark="${G}●${N}"; st="NS ✓ ${ip} ${res}/${tot} ${ms}ms"
      alive+="$r"$'\n'
    elif [ "$why" = "silent" ]; then
      FAILS[$r]=0; up=$((up+1)); mark="${G}●${N}"; st="buhay ${ms}ms ${Y}(NS tahimik)${N}"
      alive+="$r"$'\n'
    else
      FAILS[$r]=$(( ${FAILS[$r]:-0} + 1 )); down=$((down+1)); mark="${R}●${N}"
      st="${R}DOWN${N} x${FAILS[$r]} (${why:-timeout})"
    fi
    t="v4"; [[ "$r" == *:* ]] && t="v6"
    lines+="$mark $r $t $st"$'\n'
    if [ ${#RSL[@]} -le 10 ] && [ -s "$tmp/$i.d" ]; then
      while IFS= read -r d; do lines+="   $d"$'\n'; done < "$tmp/$i.d"
    fi
    i=$((i+1))
  done
  local v6s
  if [ "$(cat "$tmp/v6" 2>/dev/null)" = "ok" ]; then v6s="${G}IPv6 OK${N}"; else v6s="${R}IPv6 WALA${N}"; fi
  {
    printf '%s\n' "${B}RESOLVER KEEPER${N}  $(date +%H:%M:%S)"
    printf '%s\n' "$v6s  NS:${#NSL[@]}  Resolver:${#RSL[@]}"
    printf '%s\n\n' "Buhay:${G}${up}${N}  Patay:${R}${down}${N}"
    printf '%s' "$lines"
  } > "$STATUS"
  printf '%s' "$alive" > "$ALIVE_FILE.tmp" && mv "$ALIVE_FILE.tmp" "$ALIVE_FILE"
  rm -rf "$tmp"
}

draw() {
  local l
  printf '\033[H'
  [ -f "$STATUS" ] && while IFS= read -r l; do printf '%s\033[K\n' "$l"; done < "$STATUS"
  printf '\033[K\n\033[KCtrl+C = balik sa menu\033[J'
}

monitor_fg() {
  load_lists
  [ ${#RSL[@]} -eq 0 ] && { msg "Walang resolver pa. Gamitin muna ang option 2."; return; }
  STOP=0; trap 'STOP=1' INT
  printf '\033[2J\033[H'
  echo "Sinusubukan ang ${#RSL[@]} resolver... sandali lang."
  printf '\033[?25l'
  local t0 rem
  while [ $STOP -eq 0 ]; do
    t0=$SECONDS
    cycle
    draw
    rem=$(( INTERVAL - (SECONDS - t0) ))
    if (( rem > 0 )) && [ $STOP -eq 0 ]; then sleep "$rem" & wait $!; fi
  done
  trap - INT; printf '\033[?25h\n'
}

daemon_loop() {
  local t0 rem
  while true; do
    t0=$SECONDS
    cycle
    rem=$(( INTERVAL - (SECONDS - t0) ))
    (( rem > 0 )) && sleep "$rem"
  done
}

daemon_running() { [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF")" 2>/dev/null; }

start_bg() {
  if daemon_running; then msg "Tumatakbo na sa background (PID $(cat "$PIDF"))."; return; fi
  nohup "$SELF" --daemon >/dev/null 2>&1 &
  echo $! > "$PIDF"
  disown 2>/dev/null
  command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock
  msg "${G}Tumatakbo na sa background.${N} Gamitin ang option 7 para makita."
}

stop_bg() {
  if daemon_running; then kill "$(cat "$PIDF")"; rm -f "$PIDF"; msg "Naitigil."
  else rm -f "$PIDF"; msg "Hindi naman tumatakbo."; fi
}

view_bg() {
  daemon_running || { msg "Hindi tumatakbo ang background. Gamitin ang option 6."; return; }
  STOP=0; trap 'STOP=1' INT
  printf '\033[2J\033[?25l'
  while [ $STOP -eq 0 ]; do
    draw
    sleep 1 & wait $!
  done
  trap - INT; printf '\033[?25h\n'
}

main_menu() {
  local c bg
  while true; do
    load_lists
    if daemon_running; then bg="${G}NAKA-ON${N}"; else bg="${Y}patay${N}"; fi
    clear
    echo "${B}=== RESOLVER KEEPER ===${N}"
    echo "NS: ${#NSL[@]}   Resolver: ${#RSL[@]}   Background: $bg"
    echo
    echo "1) Magdagdag ng Nameserver (NS)"
    echo "2) Magdagdag ng Resolver (marami)"
    echo "3) Listahan"
    echo "4) Magtanggal"
    echo "5) START live monitor (5 sec)"
    echo "6) Patakbuhin sa background"
    echo "7) Tingnan ang background"
    echo "8) Itigil ang background"
    echo "9) Import resolvers galing file"
    echo "0) Labas"
    read -rp "Piliin: " c
    case "$c" in
      1) add_items "$NS_FILE" valid_ns "Ilagay ang nameserver (hal. ns.example.com):" ;;
      2) add_items "$RS_FILE" valid_ip "Ilagay ang resolver IP (IPv4 o IPv6):" ;;
      3) show_lists; pause ;;
      4) remove_items ;;
      5) monitor_fg ;;
      6) start_bg ;;
      7) view_bg ;;
      8) stop_bg ;;
      9) import_file ;;
      0) clear; exit 0 ;;
    esac
  done
}

need_dig
case "$1" in
  --daemon) daemon_loop ;;
  run) monitor_fg ;;
  *) install_cmd; main_menu ;;
esac
