#!/usr/bin/env bash
# 网页版需要两个额外文件（本机数据库 drift 用）：
#   web/drift_worker.js  由 web/drift_worker.dart 编译得到
#   web/sqlite3.wasm     从 sqlite3 官方发布页下载，版本与 pubspec.lock 里的 sqlite3 一致
# 在 app/ 目录下运行（需要先 flutter pub get）。CI 的 web 工作流会自动执行。
set -euo pipefail
cd "$(dirname "$0")/.."

dart compile js -O4 -o web/drift_worker.js web/drift_worker.dart

ver=$(awk '/^  sqlite3:$/{f=1} f&&/version:/{gsub(/"/,"",$2); print $2; exit}' pubspec.lock)
echo "sqlite3 版本：$ver"
curl -fsSL --retry 4 --retry-delay 3 -o web/sqlite3.wasm \
  "https://github.com/simolus3/sqlite3.dart/releases/download/sqlite3-${ver}/sqlite3.wasm"
ls -l web/drift_worker.js web/sqlite3.wasm
