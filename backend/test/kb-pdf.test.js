const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { EventEmitter } = require('node:events');
const { KB_PDFS } = require('../src/kbPdfs');
const { createKbPdfHandler } = require('../src/kbPdfProxy');

function mockRes() {
  const res = new EventEmitter();
  res.headers = {};
  res.statusCode = 200;
  res.body = [];
  res.headersSent = false;
  res.destroyed = false;
  res.status = (code) => { res.statusCode = code; return res; };
  res.setHeader = (name, value) => { res.headers[name.toLowerCase()] = value; };
  res.getHeader = (name) => res.headers[name.toLowerCase()];
  res.json = (body) => { res.headersSent = true; res.body.push(Buffer.from(JSON.stringify(body))); res.emit('finish'); return res; };
  res.write = (chunk) => { res.headersSent = true; res.body.push(Buffer.from(chunk)); return true; };
  res.end = (chunk) => {
    if (chunk) res.write(chunk);
    res.headersSent = true;
    res.emit('finish');
    return res;
  };
  res.destroy = () => { res.destroyed = true; res.emit('close'); };
  return res;
}

async function runHandler(handler, req) {
  const res = mockRes();
  const done = new Promise((resolve) => res.once('finish', resolve));
  await handler(req, res);
  await done;
  return res;
}

describe('原书 PDF 目录', () => {
  it('33 本书名与 object 名唯一，元数据完整', () => {
    assert.equal(KB_PDFS.length, 33);
    assert.equal(new Set(KB_PDFS.map((x) => x.book)).size, 33);
    assert.equal(new Set(KB_PDFS.map((x) => x.file)).size, 33);
    assert.equal(KB_PDFS.reduce((sum, x) => sum + x.bytes, 0), 501793890);
    for (const entry of KB_PDFS) {
      assert.match(entry.file, /^[a-z0-9][a-z0-9-]*\.pdf$/);
      assert.ok(entry.bytes > 0 && entry.bytes <= 50 * 1024 * 1024, entry.book);
      assert.ok(Number.isInteger(entry.off) && entry.off >= 0, entry.book);
      assert.ok(Number.isInteger(entry.lastBookPage) && entry.lastBookPage > 0, entry.book);
      assert.ok(Number.isInteger(entry.pages) && entry.pages > entry.lastBookPage, entry.book);
    }
  });

  it('前端 KB_PDF 与后端白名单逐本一致', () => {
    const source = fs.readFileSync(path.join(__dirname, '../../frontend/src/pages/Kb.tsx'), 'utf8');
    for (const entry of KB_PDFS) {
      const escapedBook = entry.book.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
      const pattern = new RegExp(
        `'${escapedBook}': \\{ file: '${entry.file}', size: '[^']+', off: ${entry.off}, lastBookPage: ${entry.lastBookPage} \\}`,
      );
      assert.match(source, pattern, entry.book);
    }
    assert.doesNotMatch(source, /\/kb-pdfs\//);
  });
});

describe('原书 PDF 代理', () => {
  const catalog = [{ book: '测试书', file: 'test-book.pdf', bytes: 10, off: 2, lastBookPage: 8, pages: 11 }];
  const env = { SUPABASE_URL: 'https://example.supabase.co/', SUPABASE_SERVICE_ROLE_KEY: 'test-service-key' };

  it('只允许白名单精确书名，路径穿越不触达上游', async () => {
    let calls = 0;
    const handler = createKbPdfHandler({
      catalog,
      env,
      fetchImpl: async () => { calls += 1; throw new Error('should not call'); },
    });
    for (const book of ['../test-book.pdf', 'test-book.pdf', '测试书/..', '不存在']) {
      const req = new EventEmitter();
      req.method = 'GET';
      req.query = { book };
      req.headers = {};
      const res = await runHandler(handler, req);
      assert.equal(res.statusCode, 404, book);
    }
    assert.equal(calls, 0);
  });

  it('透传 Range 与上游分段响应头并流式返回', async () => {
    let seen;
    const handler = createKbPdfHandler({
      catalog,
      env,
      fetchImpl: async (url, init) => {
        seen = { url, init };
        return new Response('0123', {
          status: 206,
          headers: {
            'Content-Type': 'application/pdf',
            'Content-Length': '4',
            'Content-Range': 'bytes 0-3/10',
            'Accept-Ranges': 'bytes',
            ETag: '"abc"',
          },
        });
      },
    });
    const req = new EventEmitter();
    req.method = 'GET';
    req.query = { book: '测试书' };
    req.headers = { range: 'bytes=0-3', 'if-none-match': '"old"' };
    const res = await runHandler(handler, req);
    assert.equal(seen.url, 'https://example.supabase.co/storage/v1/object/authenticated/kb-pdfs/test-book.pdf');
    assert.equal(seen.init.headers.range, 'bytes=0-3');
    assert.equal(seen.init.headers['if-none-match'], '"old"');
    assert.equal(seen.init.headers.Authorization, 'Bearer test-service-key');
    assert.equal(res.statusCode, 206);
    assert.equal(res.headers['content-range'], 'bytes 0-3/10');
    assert.equal(res.headers['cache-control'], 'private, no-cache');
    assert.equal(Buffer.concat(res.body).toString(), '0123');
  });

  it('整本下载计限额，超限 429 大白话且不触达上游', async () => {
    let calls = 0;
    const seen = [];
    const handler = createKbPdfHandler({
      catalog, env,
      fetchImpl: async () => { calls += 1; return new Response('0123456789'); },
      quotaFn: async (profileId, bytes) => { seen.push([profileId, bytes]); return { allowed: false, reason: 'account' }; },
    });
    const req = new EventEmitter();
    req.method = 'GET';
    req.query = { book: '测试书', download: '1' };
    req.headers = {};
    req.profileId = '42';
    const res = await runHandler(handler, req);
    assert.equal(res.statusCode, 429);
    assert.match(Buffer.concat(res.body).toString(), /今天下载的课本已经够多了/);
    assert.deepEqual(seen, [['42', 10]]);
    assert.equal(calls, 0);
  });

  it('在线查阅 Range 分段不计限额', async () => {
    let quotaCalls = 0;
    const handler = createKbPdfHandler({
      catalog, env,
      fetchImpl: async () => new Response('0123', { status: 206, headers: { 'Content-Range': 'bytes 0-3/10' } }),
      quotaFn: async () => { quotaCalls += 1; return { allowed: false, reason: 'site' }; },
    });
    const req = new EventEmitter();
    req.method = 'GET';
    req.query = { book: '测试书' };
    req.headers = { range: 'bytes=0-3' };
    const res = await runHandler(handler, req);
    assert.equal(res.statusCode, 206);
    assert.equal(quotaCalls, 0);
  });

  it('限额计数异常时放行下载，不挡正常使用', async () => {
    const handler = createKbPdfHandler({
      catalog, env,
      fetchImpl: async () => new Response('0123456789'),
      quotaFn: async () => { throw new Error('db down'); },
    });
    const req = new EventEmitter();
    req.method = 'GET';
    req.query = { book: '测试书', download: '1' };
    req.headers = {};
    const res = await runHandler(handler, req);
    assert.equal(res.statusCode, 200);
    assert.equal(Buffer.concat(res.body).toString(), '0123456789');
  });

  it('未配置 Storage 时明确失败，不回退公开路径', async () => {
    const handler = createKbPdfHandler({ catalog, env: {}, fetchImpl: async () => { throw new Error('no'); } });
    const req = new EventEmitter();
    req.method = 'GET';
    req.query = { book: '测试书' };
    req.headers = {};
    const res = await runHandler(handler, req);
    assert.equal(res.statusCode, 500);
    assert.match(Buffer.concat(res.body).toString(), /kb_pdf_storage_not_configured/);
  });
});
