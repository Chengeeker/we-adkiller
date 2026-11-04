import { readFile } from 'node:fs/promises';

// Uses an already established local CDP bridge; it does not inject native code.
const action = process.argv[2];
if (Number(process.versions.node.split('.')[0]) < 22 || typeof WebSocket !== 'function') {
    console.error('Node.js 22 or newer is required.');
    process.exit(1);
}
if (!['apply', 'restore', 'status'].includes(action)) {
    console.error('Usage: node tools/FilterPages.mjs apply|restore|status (Node.js 22+)');
    process.exit(1);
}
const source = await readFile(new URL('./PageFilter.js', import.meta.url), 'utf8');
const socket = new WebSocket('ws://127.0.0.1:62000');
const pending = new Map();
let nextId = 0;
socket.addEventListener('message', event => {
    let message;
    try { message = JSON.parse(event.data); } catch { return; }
    const request = pending.get(message.id);
    if (!request) return;
    pending.delete(message.id);
    clearTimeout(request.timer);
    if (message.error) request.reject(new Error(`CDP error ${message.error.code}`));
    else request.resolve(message.result);
});
socket.addEventListener('close', () => {
    for (const request of pending.values()) {
        clearTimeout(request.timer);
        request.reject(new Error('Bridge disconnected'));
    }
    pending.clear();
});
function send(method, params = {}, sessionId) {
    const id = ++nextId;
    return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
            pending.delete(id);
            reject(new Error(`Timeout: ${method}`));
        }, 8000);
        pending.set(id, { resolve, reject, timer });
        try {
            socket.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
        } catch {
            clearTimeout(timer);
            pending.delete(id);
            reject(new Error('Bridge connection is not open'));
        }
    });
}
function isSupported(target) {
    if (target.type !== 'page') return false;
    try {
        const u = new URL(target.url);
        return (u.origin === 'https://mp.weixin.qq.com' && (u.pathname === '/s' || u.pathname.startsWith('/s/'))) ||
            (u.protocol === 'weixin:' && u.host === 'resourceid' && u.pathname === '/SubscriptionDisorder/disorder.html');
    } catch { return false; }
}
try {
    await new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error('Bridge connection timeout')), 8000);
        socket.addEventListener('open', () => { clearTimeout(timer); resolve(); }, { once: true });
        socket.addEventListener('error', () => { clearTimeout(timer); reject(new Error('Local CDP bridge unavailable')); }, { once: true });
    });
    const targets = (await send('Target.getTargets')).targetInfos.filter(isSupported);
    let processed = 0;
    for (const target of targets) {
        let sessionId;
        try {
            ({ sessionId } = await send('Target.attachToTarget', { targetId: target.targetId, flatten: true }));
            const response = await send('Runtime.evaluate', {
                expression: `(${source})(${JSON.stringify(action)})`, returnByValue: true,
            }, sessionId);
            if (response.exceptionDetails) {
                const description = response.exceptionDetails.exception?.description || '';
                if (description.split('\n')[0] === 'Error: Unsupported page') continue; // Empty preload document.
                throw new Error('Page filter rejected this document');
            }
            const result = response.result?.value;
            if (!result || !['article', 'subscription'].includes(result.kind)) throw new Error('Invalid filter response');
            console.log(JSON.stringify(result)); // Counts only; never article URLs or content.
            processed++;
        } finally {
            if (sessionId) await send('Target.detachFromTarget', { sessionId }).catch(() => {});
        }
    }
    if (!processed) throw new Error('No supported loaded page; open an article or subscription list first');
} catch (error) {
    console.error(error.message);
    process.exitCode = 1;
} finally {
    socket.close();
}
