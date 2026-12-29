/// 非 Web 平台占位：与 fetch_web.dart 同签名。
/// 原生端在统一 HTTP 层落地前没有自带 fetch，
/// 调用方应注入 DiagnosisTransport；未注入时明确抛错，
/// 不编造数据、不静默返回空结果冒充空态。
library;

Future<({int status, String body})> diagnosisFetch(
  String url, {
  required String method,
  String? jsonBody,
  required Duration timeout,
}) {
  throw UnsupportedError('当前平台没有自带 fetch，请注入 DiagnosisTransport（统一 HTTP 层）');
}
