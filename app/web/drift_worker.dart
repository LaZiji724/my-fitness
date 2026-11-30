// 网页版里 drift（本机数据库）用的后台 worker，入口代码。
// 编译方法见 tool/build_web_assets.sh（CI 里会自动编译成 web/drift_worker.js）。
import 'package:drift/wasm.dart';

void main() {
  WasmDatabase.workerMainForOpen();
}
