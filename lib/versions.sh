# shellcheck shell=bash
# Xử lý version app từ output `morphe-desktop list-versions`.
# File này được source từ patch.sh, không chạy trực tiếp.

extract_versions() { # file -> "version patches" mỗi dòng
  local file="$1" out

  out="$(sed -n '/Most common compatible versions/,/^[[:space:]]*$/p' "$file" |
    sed -nE 's/^[[:space:]]*([0-9]+(\.[0-9]+)+)[[:space:]]+\(([0-9]+)[[:space:]]+patches\).*/\1 \3/p')"

  if [ -z "$out" ]; then
    out="$(grep -oE '[0-9]+(\.[0-9]+)+' "$file" | awk '{ print $1, 0 }' | sort -u)"
  fi

  printf '%s\n' "$out"
}

pick_latest_version() { # stdin: "version patches"
  awk '
    function vercmp(a, b,    na, nb, i, x, y) {
      na = split(a, A, ".")
      nb = split(b, B, ".")
      for (i = 1; i <= na || i <= nb; i++) {
        x = (i <= na) ? A[i] + 0 : 0
        y = (i <= nb) ? B[i] + 0 : 0
        if (x < y) return -1
        if (x > y) return 1
      }
      return 0
    }
    NF >= 2 {
      p = $2 + 0
      if (p > bestPatches ||
        (p == bestPatches && (best == "" || vercmp($1, best) > 0))) {
        bestPatches = p
        best = $1
      }
    }
    END { if (best != "") print best }'
}

to_apkmirror_version() { printf '%s' "$1" | tr '.' '-'; }
