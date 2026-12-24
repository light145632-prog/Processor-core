#!/usr/bin/env bash
# Формальная проверка через riscv-formal.
#   formal/run.sh             все проверки
#   formal/run.sh 'insn_lw'   только те, чьё имя подходит под регулярное выражение
# Результаты: build/formal/<проверка>/, сводка - build/formal/summary.txt
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
pattern=${1:-.}
rf=$root/build/third_party/riscv-formal
export PATH="$root/formal:$root/.venv/bin:$PATH"

core=$rf/cores/tandem
rm -rf "$core"
mkdir -p "$core" "$root/build/formal"
cp rtl/*.sv formal/*.sv formal/checks.cfg "$core/"
(cd "$core" && python3 ../../checks/genchecks.py > genchecks.log)

one() {
  name=$1
  out=$root/build/formal/$name
  start=$SECONDS
  # Код возврата не годится: riscv-formal разрешает sby и pass, и fail,
  # и при найденной ошибке он тоже нулевой. Результат - в строке DONE.
  timeout "${LIMIT:-1800}" yowasp-sby -f \
    --yosys yowasp-yosys --smtbmc yowasp-yosys-smtbmc --witness yowasp-yosys-witness \
    -d "$out" "$core/checks/$name.sby" > "$out.log" 2>&1 || true
  res=$(sed -n 's/.*DONE (\([A-Z]*\).*/\1/p' "$out.log")
  res=${res:-TIMEOUT}
  echo "$res $name $((SECONDS - start))s"
}
export -f one; export root core
ls "$core/checks" | sed -n 's/\.sby$//p' | grep -E "$pattern" \
  | xargs -P "${JOBS:-$(nproc)}" -I{} bash -c 'one {}' | tee "$root/build/formal/summary.txt"
awk '{n[$1]++} END {printf "итого:"; for (k in n) printf " %s %d", k, n[k]; print ""}' "$root/build/formal/summary.txt"
! grep -qv '^PASS' "$root/build/formal/summary.txt"
