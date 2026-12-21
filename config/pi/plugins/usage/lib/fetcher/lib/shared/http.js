const MAX_JSON_RESPONSE_BYTES = 1_000_000;
export async function readTextLimited(response, maxBytes = MAX_JSON_RESPONSE_BYTES) {
    const contentLength = Number(response.headers?.get?.("content-length"));
    if (Number.isFinite(contentLength) && contentLength > maxBytes) {
        throw new Error("response-too-large");
    }
    const reader = response.body?.getReader();
    if (!reader) {
        if (typeof response.text === "function") {
            return await response.text();
        }
        if (typeof response.json === "function") {
            const obj = await response.json();
            return JSON.stringify(obj);
        }
        return "";
    }
    const chunks = [];
    let totalBytes = 0;
    try {
        while (true) {
            const { done, value } = await reader.read();
            if (done)
                break;
            totalBytes += value.byteLength;
            if (totalBytes > maxBytes) {
                await reader.cancel();
                throw new Error("response-too-large");
            }
            chunks.push(value);
        }
    }
    finally {
        reader.releaseLock();
    }
    const bytes = new Uint8Array(totalBytes);
    let offset = 0;
    for (const chunk of chunks) {
        bytes.set(chunk, offset);
        offset += chunk.byteLength;
    }
    return new TextDecoder().decode(bytes);
}
export async function fetchJson(url, init = {}, timeoutMs = 10_000, fetchImpl = fetch) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
        // Never follow a redirect while an authorization header may be attached.
        const response = await fetchImpl(url, { ...init, redirect: "error", signal: controller.signal });
        if (!response.ok)
            throw new Error(`HTTP ${response.status}`);
        const text = await readTextLimited(response, MAX_JSON_RESPONSE_BYTES);
        return { response, data: JSON.parse(text) };
    }
    finally {
        clearTimeout(timer);
    }
}
