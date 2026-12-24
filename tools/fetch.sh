#!/bin/sh
# Скачивает сторонние исходники точно тех версий, на которых ядро проверено.
set -e
mkdir -p "$1" && cd "$1"

get() { # каталог, репозиторий, коммит
  [ "$(git -C "$1" rev-parse HEAD 2>/dev/null)" = "$3" ] && return
  rm -rf "$1" && git init -q "$1"
  git -C "$1" fetch -q --depth 1 "https://github.com/$2" "$3"
  git -C "$1" checkout -q FETCH_HEAD
  echo "$1: $3"
}

get riscv-tests    riscv-software-src/riscv-tests d11abcf43810c3f3abcb3e033d4b7de165cd07e7
get riscv-test-env riscv/riscv-test-env           6de71edb142be36319e380ce782c3d1830c65d68
get riscv-formal   YosysHQ/riscv-formal           c992aa61fdfe0846c5ed90324c596202a1c69b76
get coremark       eembc/coremark                 96a71e474305e2ba177bcc5427a46f5429582bc8
