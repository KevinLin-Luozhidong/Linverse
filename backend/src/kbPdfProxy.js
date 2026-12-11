// 原书 PDF 代理：浏览器只访问本站 /api/kb/pdf，服务端再用 service_role
// 从 Supabase 私有 bucket 取文件。全局中间件已先校验站点门与账号凭证；
// 这里再用精确书名白名单映射到固定 object 名，请求参数永远不拼路径，
// 因此 ../、斜杠或任意 object 名都无法越出 33 本课本范围。
const { Readable } = require('node:stream');
const { KB_PDFS } = require('./kbPdfs');

const BUCKET = 'kb-pdfs';
const FORWARD_REQUEST_HEADERS = ['range', 'if-range', 'if-none-match', 'if-modified-since'];
const FORWARD_RESPONSE_HEADERS = [
  'content-type',
  'content-length',
  'content-range',
  'accept-ranges',
  'etag',
  'last-modified',
];

function storageObjectUrl(env, file) {
  const base = String(env.SUPABASE_URL || '').replace(/\/+$/, '');
  return `${base}/storage/v1/object/authenticated/${BUCKET}/${encodeURIComponent(file)}`;
}

function createKbPdfHandler({ catalog = KB_PDFS, env = process.env, fetchImpl = globalThis.fetch } = {}) {
  const byBook = new Map(catalog.map((entry) => [entry.book, entry]));

  return async function kbPdfHandler(req, res) {
    const book = typeof req.query?.book === 'string' ? req.query.book : '';
    const entry = byBook.get(book);
    if (!entry) {
      return res.status(404).json({ error: 'kb_pdf_not_found', message: '该书暂无原书 PDF' });
    }
    if (!env.SUPABASE_URL || !env.SUPABASE_SERVICE_ROLE_KEY) {
      return res.status(500).json({
        error: 'kb_pdf_storage_not_configured',
        message: '原书 PDF 存储未配置',
      });
    }

    const headers = {
      Authorization: `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`,
      apikey: env.SUPABASE_SERVICE_ROLE_KEY,
      // Range 字节数必须与实际流一致，不让上游压缩改变长度口径。
      'Accept-Encoding': 'identity',
    };
    for (const name of FORWARD_REQUEST_HEADERS) {
      const value = req.headers?.[name];
      if (typeof value === 'string' && value) headers[name] = value;
    }

    const controller = new AbortController();
    const abortUpstream = () => controller.abort();
    req.once?.('aborted', abortUpstream);
    res.once?.('close', abortUpstream);

    let upstream;
    try {
      upstream = await fetchImpl(storageObjectUrl(env, entry.file), {
        method: req.method === 'HEAD' ? 'HEAD' : 'GET',
        headers,
        redirect: 'error',
        signal: controller.signal,
      });
    } catch (error) {
      req.removeListener?.('aborted', abortUpstream);
      res.removeListener?.('close', abortUpstream);
      if (res.headersSent || res.destroyed) return undefined;
      return res.status(502).json({
        error: 'kb_pdf_upstream_failed',
        message: '原书 PDF 暂时取不到，请稍后重试',
      });
    }

    if (!upstream.ok && upstream.status !== 304) {
      req.removeListener?.('aborted', abortUpstream);
      res.removeListener?.('close', abortUpstream);
      // 不透传上游错误正文，避免把 Storage 内部信息带给浏览器。
      try { await upstream.body?.cancel(); } catch { /* 上游已关闭即可 */ }
      const status = upstream.status === 404 ? 404 : 502;
      return res.status(status).json({
        error: status === 404 ? 'kb_pdf_not_found' : 'kb_pdf_upstream_failed',
        message: status === 404 ? '该书暂无原书 PDF' : '原书 PDF 暂时取不到，请稍后重试',
      });
    }

    res.status(upstream.status);
    for (const name of FORWARD_RESPONSE_HEADERS) {
      // fetch 会自动解压；若上游仍带 content-encoding，原 content-length 已不对应实际流。
      if (name === 'content-length' && upstream.headers.get('content-encoding')) continue;
      const value = upstream.headers.get(name);
      if (value) res.setHeader(name, value);
    }
    if (!res.getHeader?.('content-type')) res.setHeader('Content-Type', 'application/pdf');
    if (!res.getHeader?.('accept-ranges')) res.setHeader('Accept-Ranges', 'bytes');
    // 每次都回源校验鉴权；ETag 仍可让未变化的分段走 304。
    res.setHeader('Cache-Control', 'private, no-cache');
    res.setHeader('Content-Disposition', `inline; filename="${entry.file}"`);
    res.setHeader('X-Content-Type-Options', 'nosniff');

    if (req.method === 'HEAD' || upstream.status === 304 || !upstream.body) {
      req.removeListener?.('aborted', abortUpstream);
      res.removeListener?.('close', abortUpstream);
      return res.end();
    }

    const stream = Readable.fromWeb(upstream.body);
    stream.once('error', () => {
      if (!res.headersSent) {
        res.status(502).json({
          error: 'kb_pdf_upstream_failed',
          message: '原书 PDF 暂时取不到，请稍后重试',
        });
      } else {
        res.destroy();
      }
    });
    stream.once('end', () => {
      req.removeListener?.('aborted', abortUpstream);
      res.removeListener?.('close', abortUpstream);
    });
    return stream.pipe(res);
  };
}

module.exports = { BUCKET, createKbPdfHandler, storageObjectUrl };
