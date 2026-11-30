// 只有网页版才会用到的浏览器能力（下载文件、刷新页面、提示音）。
// 手机版走 stub，什么也不做；网页版走 web_support_web.dart。
export 'web_support_stub.dart' if (dart.library.js_interop) 'web_support_web.dart';
