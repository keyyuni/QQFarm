#!/usr/bin/env bash
# CI 构建脚本：theos 本体只支持 traditional / rootless 两种 package scheme，
# roothide 用的是 roothide 自己 fork 的 theos，这里不打。
set -uo pipefail

mkdir -p out ci-logs
failed=()

for scheme in traditional rootless; do
  echo "=== build: $scheme ==="
  rm -rf packages .theos

  if [ "$scheme" = "traditional" ]; then
    make package FINALPACKAGE=1 2>&1 | tee "ci-logs/build-$scheme.log"
  else
    THEOS_PACKAGE_SCHEME="$scheme" make package FINALPACKAGE=1 2>&1 | tee "ci-logs/build-$scheme.log"
  fi

  # 以「有没有产出 deb」为准，make 的退出码有时会被退化处理掩盖
  if compgen -G "packages/*.deb" >/dev/null; then
    for f in packages/*.deb; do
      echo "--- $(basename "$f") ---"
      dpkg-deb -I "$f" | sed -n '1,15p' || true
      dpkg-deb -c "$f" | sed -n '1,15p' || true
      cp "$f" "out/${scheme}-$(basename "$f")"
    done
    find .theos/obj -name "QQFarm.dylib" -exec cp {} "out/${scheme}-QQFarm.dylib" \; 2>/dev/null || true
    echo "[ok] $scheme"
  else
    failed+=("$scheme")
    echo "::warning::$scheme 没有产出 deb"
  fi
done

echo "=== out ==="
ls -lh out/ 2>/dev/null || true

{
  echo "## 构建结果"
  if [ ${#failed[@]} -gt 0 ]; then
    echo "失败：${failed[*]}"
  else
    echo "全部成功"
  fi
  ls -lh out/ 2>/dev/null || true
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

if [ -z "$(ls -A out 2>/dev/null)" ]; then
  echo "::error::一个 deb 都没产出，日志见 ci-logs 分支"
  exit 1
fi

if [ ${#failed[@]} -gt 0 ]; then
  echo "::warning::部分 scheme 失败：${failed[*]}"
fi
exit 0
