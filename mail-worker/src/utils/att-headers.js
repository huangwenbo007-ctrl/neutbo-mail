const inlineImageTypes = new Set([
	'image/jpeg', 'image/jpg', 'image/png', 'image/gif', 'image/webp',
	'image/avif', 'image/bmp', 'image/x-icon', 'image/vnd.microsoft.icon',
]);

export function fileDisposition(disposition, filename) {
	const name = String(filename || '').slice(0, 255).toWellFormed()
		.replace(/[\x00-\x1f\x7f\\/]/g, '_').trim();
	if (!name) return disposition;

	const fallback = name.replace(/[^\x20-\x7e]|["\\%]/g, '_');
	const encoded = encodeURIComponent(name).replace(/['()*]/g,
		char => '%' + char.charCodeAt(0).toString(16).toUpperCase());
	return `${disposition}; filename="${fallback}"; filename*=UTF-8''${encoded}`;
}

function savedFilename(disposition) {
	const encoded = /;\s*filename\*=utf-8'[^']*'([^;\s]+)/i.exec(disposition)?.[1];
	if (encoded) {
		try {
			return decodeURIComponent(encoded);
		} catch {
			// Some old objects only have a usable fallback filename.
		}
	}
	const match = /;\s*filename\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;]+))/i.exec(disposition);
	return match?.[1]?.replace(/\\(.)/g, '$1') ?? match?.[2];
}

export function publicFileHeaders({ contentType, contentDisposition, cacheControl } = {}) {
	const type = typeof contentType === 'string' ? contentType.split(';', 1)[0].trim().toLowerCase() : '';
	const saved = typeof contentDisposition === 'string' ? contentDisposition : '';
	const inline = inlineImageTypes.has(type) && !/^\s*attachment\b/i.test(saved);
	const safeType = /^[\w!#$&^.+-]+\/[\w!#$&^.+-]+$/.test(type) && !/svg|html|xml|javascript|ecmascript/.test(type);
	const headers = {
		'Content-Type': safeType ? type : 'application/octet-stream',
		'Content-Disposition': fileDisposition(inline ? 'inline' : 'attachment', savedFilename(saved)),
		'Content-Security-Policy': 'sandbox',
		'X-Content-Type-Options': 'nosniff',
	};
	if (inline && cacheControl && /^[\x20-\x7e]+$/.test(cacheControl)) {
		headers['Cache-Control'] = cacheControl;
	} else {
		headers['Cache-Control'] = 'no-store';
	}
	return headers;
}
