const filename = 'Neutbo_Mail_0.2.4_ARM64.apk';
const releaseUrl = 'https://github.com/huangwenbo007-ctrl/neutbo-mail-project/releases/download/android-v0.2.4/' + filename;
const apkMime = 'application/vnd.android.package-archive';

export const androidDownloadPath = '/downloads/' + filename;

export async function serveAndroidDownload(request, fetchAsset = fetch) {
	if (request.method !== 'GET' && request.method !== 'HEAD') {
		return new Response(null, { status: 405, headers: { Allow: 'GET, HEAD' } });
	}

	const headers = new Headers();
	for (const name of ['Range', 'If-Range']) {
		const value = request.headers.get(name);
		if (value !== null) headers.set(name, value);
	}
	for (let attempt = 0; attempt < 2; attempt++) {
		const controller = new AbortController();
		const timer = setTimeout(() => controller.abort(), 5000);
		const options = { method: request.method, headers, redirect: 'manual', signal: controller.signal };
		let asset;
		try {
			asset = await fetchAsset(releaseUrl, options);
			if (asset.status === 302 || asset.status === 307) {
				const redirect = asset.headers.get('Location');
				await asset.body?.cancel();
				const location = redirect ? new URL(redirect) : null;
				if (location?.origin !== 'https://release-assets.githubusercontent.com' ||
					location.username || location.password) break;
				asset = await fetchAsset(location.href, options);
			}
		} catch {
			continue;
		} finally {
			clearTimeout(timer);
		}

		if (asset.status === 416) {
			const range = asset.headers.get('Content-Range');
			await asset.body?.cancel();
			return new Response(null, {
				status: 416,
				headers: range ? { 'Content-Range': range } : undefined,
			});
		}

		const mime = asset.headers.get('Content-Type')?.split(';', 1)[0];
		if ((asset.status === 200 || asset.status === 206) &&
			(mime === apkMime || mime === 'application/octet-stream') &&
			(asset.status !== 206 || asset.headers.has('Content-Range'))) {
			const responseHeaders = new Headers({
				'Content-Type': apkMime,
				'Content-Disposition': 'attachment; filename="' + filename + '"',
				'X-Content-Type-Options': 'nosniff',
				'Accept-Ranges': 'bytes',
				'Cache-Control': 'public, max-age=3600',
			});
			for (const name of ['Content-Length', 'Content-Range', 'ETag', 'Last-Modified']) {
				const value = asset.headers.get(name);
				if (value !== null) responseHeaders.set(name, value);
			}
			return new Response(request.method === 'HEAD' ? null : asset.body, {
				status: asset.status,
				headers: responseHeaders,
			});
		}
		await asset.body?.cancel();
	}

	return new Response('暂时无法下载。请返回官网使用 GitHub 备用下载，或稍后重试。', {
		status: 502,
		headers: { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store' },
	});
}
