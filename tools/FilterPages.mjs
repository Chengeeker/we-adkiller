import { readFile, mkdir, writeFile, unlink, access } from 'node:fs/promises';
import { randomInt, createHash } from 'node:crypto';

// Uses an already established local CDP bridge; it does not inject native code.
const action = process.argv[2];
if (Number(process.versions.node.split('.')[0]) < 22 || typeof WebSocket !== 'function') {
    console.error('Node.js 22 or newer is required.');
    process.exit(1);
}
if (!['apply', 'restore', 'status', 'watch'].includes(action)) {
    console.error('Usage: node tools/FilterPages.mjs apply|restore|status|watch (Node.js 22+)');
    process.exit(1);
}
const source = await readFile(new URL('./PageFilter.js', import.meta.url), 'utf8');
const splashSource = await readFile(new URL('./MiniSplashCloser.js', import.meta.url), 'utf8');
const revision = createHash('sha256').update(source).digest('hex').slice(0,16);
const stopFile = new URL('../.local/page-filter.stop', import.meta.url);
if (action === 'restore' || action === 'watch') {
    await mkdir(new URL('../.local/', import.meta.url), { recursive: true });
    if (action === 'restore') await writeFile(stopFile, 'stop\n');
    else await unlink(stopFile).catch(e => { if (e.code !== 'ENOENT') throw e; });
}
const socket = new WebSocket('ws://127.0.0.1:62000');
const pending = new Map();
const sessions = new Map();
// The local bridge broadcasts replies to its clients; independent clients need distinct IDs.
let nextId = randomInt(10000, 1000000000);
let stopping = false;
socket.addEventListener('close', () => { stopping = true; });
process.on('SIGINT', () => { stopping = true; });
process.on('SIGTERM', () => { stopping = true; });
socket.addEventListener('message', event => {
    let message;
    try { message = JSON.parse(event.data); } catch { return; }
    const request = pending.get(message.id);
    if (!request) return;
    pending.delete(message.id);
    clearTimeout(request.timer);
    if (message.error) {
        const error = new Error(`CDP error ${message.error.code}`);
        error.protocolMessage = message.error.message || '';
        request.reject(error);
    }
    else request.resolve(message.result);
});
socket.addEventListener('close', () => {
    for (const request of pending.values()) {
        clearTimeout(request.timer);
        request.reject(new Error('Bridge disconnected'));
    }
    pending.clear();
});
function send(method, params = {}, sessionId, timeoutMs = 8000) {
    const id = ++nextId;
    return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
            pending.delete(id);
            const error = new Error(`Timeout: ${method}`);
            error.timedOutMethod = method;
            reject(error);
        }, timeoutMs);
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
function pageKind(target) {
    if (target.type !== 'page') return null;
    try {
        const u = new URL(target.url);
        if (u.origin === 'https://servicewechat.com' && /^\/wx71d589ea01ce3321\/\d+\/page-frame\.html$/.test(u.pathname)) return 'miniapp';
        if ((u.origin === 'https://mp.weixin.qq.com' && (u.pathname === '/s' || u.pathname.startsWith('/s/'))) ||
            (u.protocol === 'weixin:' && u.host === 'resourceid' && u.pathname === '/SubscriptionDisorder/disorder.html')) return 'page';
    } catch { }
    return null;
}
async function sweep(mode, onlyMissing = false) {
    const targets = (await send('Target.getTargets', {}, undefined, onlyMissing ? 1000 : 8000)).targetInfos.filter(pageKind);
    const live = new Set(targets.map(t => t.targetId));
    for (const [targetId, sessionId] of sessions) {
        if (live.has(targetId)) continue;
        sessions.delete(targetId);
        await send('Target.detachFromTarget', { sessionId }).catch(() => {});
    }
    let processed = 0;
    for (const target of targets) {
        let sessionId;
        try {
            sessionId = sessions.get(target.targetId);
            if (!sessionId) {
                ({ sessionId } = await send('Target.attachToTarget', { targetId: target.targetId, flatten: true }));
                if (onlyMissing) sessions.set(target.targetId, sessionId);
            }
            const miniapp = pageKind(target) === 'miniapp';
            const expression = miniapp
                ? (onlyMissing
                    ? `(() => {if(globalThis.__weAdkillerSplashClose?.owner==='we-adkiller')return {unchanged:true};return (${splashSource})('apply');})()`
                    : `(${splashSource})(${JSON.stringify(mode)})`)
                : onlyMissing
                ? `(() => {const s=document.getElementById('we-adkiller-page-filter');if(s?.dataset.owner==='we-adkiller'&&s.dataset.revision===${JSON.stringify(revision)})return {unchanged:true};const result=(${source})('apply');document.getElementById('we-adkiller-page-filter').dataset.revision=${JSON.stringify(revision)};return result;})()`
                : `(${source})(${JSON.stringify(mode)})`;
            const response = await send('Runtime.evaluate', {
                expression, returnByValue: true,
            }, sessionId);
            if (response.exceptionDetails) {
                const description = response.exceptionDetails.exception?.description || '';
                if (description.split('\n')[0] === 'Error: Unsupported page') continue; // Empty preload document.
                if (onlyMissing && description.split('\n')[0] === 'Error: Miniapp not ready') continue;
                throw new Error('Page filter rejected this document');
            }
            const result = response.result?.value;
            if (onlyMissing && result?.unchanged === true) { processed++; continue; }
            if (!result || !['article', 'subscription', 'miniapp-splash'].includes(result.kind)) throw new Error('Invalid filter response');
            console.log(JSON.stringify(result)); // Counts only; never article URLs or content.
            processed++;
        } catch (error) {
            if (!onlyMissing || !/No target with given id|Session with given id not found|Target closed|target navigated or closed|Cannot find context|Execution context was destroyed/i.test(error.protocolMessage || '')) throw error;
            sessions.delete(target.targetId);
            if (sessionId) await send('Target.detachFromTarget', { sessionId }).catch(() => {});
        } finally {
            if (sessionId && !onlyMissing) {
                sessions.delete(target.targetId);
                await send('Target.detachFromTarget', { sessionId }).catch(() => {});
            }
        }
    }
    return processed;
}
try {
    await new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error('Bridge connection timeout')), 8000);
        socket.addEventListener('open', () => { clearTimeout(timer); resolve(); }, { once: true });
        socket.addEventListener('error', () => { clearTimeout(timer); reject(new Error('Local CDP bridge unavailable')); }, { once: true });
    });
    if (action === 'watch') {
        console.log('WATCHING: current and newly opened supported pages. RestorePageFilter.cmd stops and restores.');
        let waiting = false;
        while (!stopping && !(await access(stopFile).then(() => true, () => false))) {
            try {
                await sweep('apply', true);
                if (waiting) console.log('RESUMED: page connection available.');
                waiting = false;
            } catch (error) {
                if (error.timedOutMethod !== 'Target.getTargets') throw error;
                if (!waiting) console.log('WAITING: keep a miniapp open to maintain the page connection.');
                waiting = true;
            }
            await new Promise(resolve => setTimeout(resolve, 500));
        }
        if (socket.readyState === WebSocket.OPEN) await sweep('restore');
        console.log('STOPPED: if the bridge disconnected, reopen pages to remove remaining styles.');
    } else if (!await sweep(action)) {
        throw new Error('No supported loaded page; open an article, subscription list, or supported miniapp first');
    }
} catch (error) {
    console.error(error.message);
    process.exitCode = 1;
} finally {
    if (socket.readyState === WebSocket.OPEN) {
        for (const sessionId of sessions.values()) await send('Target.detachFromTarget', { sessionId }).catch(() => {});
    }
    socket.close();
}
