import assert from 'node:assert/strict';
import test from 'node:test';
import { serveAndroidDownload } from '../src/downloads/android.mjs';

const endpoint = 'https://mail.neutbo.com/downloads/Neutbo_Mail_0.2.4_ARM64.apk';
const cdn = 'https://release-assets.githubusercontent.com/example';
const redirect = () => new Response(null, { status: 302, headers: { location: cdn } });

test('forwards a resumed download and sends it as an APK attachment', async () => {
  const request = new Request(endpoint, {
    headers: { range: 'bytes=32-34', 'if-range': '"file"', cookie: 'private' },
  });
  const response = await serveAndroidDownload(request, async (url, options) => {
    assert.equal(options.headers.get('range'), 'bytes=32-34');
    assert.equal(options.headers.get('if-range'), '"file"');
    assert.equal(options.headers.has('cookie'), false);
    if (url !== cdn) return redirect();
    return new Response(new Uint8Array([1, 2, 3]), {
      status: 206,
      headers: {
        'content-type': 'application/octet-stream',
        'content-length': '3',
        'content-range': 'bytes 32-34/19830018',
      },
    });
  });
  assert.equal(response.status, 206);
  assert.equal(response.headers.get('content-range'), 'bytes 32-34/19830018');
  assert.equal(response.headers.get('accept-ranges'), 'bytes');
  assert.match(response.headers.get('content-disposition'), /attachment; filename="Neutbo_Mail_0\.2\.4_ARM64\.apk"/);
  assert.equal(response.headers.get('content-type'), 'application/vnd.android.package-archive');
  assert.deepEqual(new Uint8Array(await response.arrayBuffer()), new Uint8Array([1, 2, 3]));
});

test('retries an upstream failure and supports HEAD', async () => {
  let calls = 0;
  const response = await serveAndroidDownload(new Request(endpoint, { method: 'HEAD' }), async (url, options) => {
    assert.equal(options.method, 'HEAD');
    if (++calls === 1) throw new Error('Connection interrupted');
    if (url !== cdn) return redirect();
    return new Response(null, {
      headers: { 'content-type': 'application/octet-stream', 'content-length': '19830018' },
    });
  });
  assert.equal(calls, 3);
  assert.equal(response.headers.get('content-length'), '19830018');
  assert.equal(response.body, null);
});

test('rejects redirects outside the GitHub asset service and ignores unsupported methods', async () => {
  const fetchUnexpectedRedirect = async () =>
    new Response(null, { status: 302, headers: { location: 'https://other.example/file' } });
  assert.equal((await serveAndroidDownload(new Request(endpoint), fetchUnexpectedRedirect)).status, 502);
  assert.equal((await serveAndroidDownload(new Request(endpoint, { method: 'POST' }), () => assert.fail())).status, 405);
});
