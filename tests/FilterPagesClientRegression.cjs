const assert = require('node:assert/strict');
const { mkdtemp, mkdir, copyFile, writeFile } = require('node:fs/promises');
const { resolve, join } = require('node:path');
const { spawn } = require('node:child_process');
const { randomUUID } = require('node:crypto');
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const { WebSocketServer } = require(process.env.WS_MODULE || 'ws');
const delay = ms => new Promise(r => setTimeout(r, ms));
async function until(check) {
    const end = Date.now() + 10000;
    while (Date.now() < end) { if (await check()) return; await delay(100); }
    throw Error('Timed out waiting for client state');
}
(async () => {
    const root = resolve(__dirname, '..');
    await mkdir(join(root, '.local'), { recursive: true });
    const temp = await mkdtemp(join(root, '.local', 'watch-client-test-'));
    await mkdir(join(temp, 'tools'));
    for (const name of ['FilterPages.mjs', 'PageFilter.js', 'MiniSplashCloser.js']) await copyFile(join(root, 'tools', name), join(temp, 'tools', name));
    const browser = await chromium.launch({ channel: process.env.TEST_BROWSER || 'msedge', headless: true });
    const server = new WebSocketServer({ host: '127.0.0.1', port: 0 });
    await new Promise(r => server.once('listening', r));
    const context = await browser.newContext();
    const fixture = '<div id="js_content"><p>Normal text</p></div><div id="page_bottom_area"><div class="mpda_bottom_container"><iframe class="iframe_ad_container iframe_adv_ad_container" src="https://wxa.wxs.qq.com/tmpl/qg/base_tmpl.html"></iframe></div></div>';
    const miniFixture = '<div id="container"><div id="page_stack">Content</div><div id="loading_overlay">Loading</div><div class="splash_ad_container ad_visible"></div></div>';
    await context.route('**/*', r => r.fulfill({ contentType: 'text/html', body: r.request().url().startsWith('https://servicewechat.com/') ? miniFixture : r.request().frame() === r.request().frame().page().mainFrame() ? fixture : '' }));
    const targets = new Map(), sessions = new Map();
    let serial = 0, watch, exit, restore, restoreExit, delayDiscovery = true;
    async function addPage(url) {
        const page = await context.newPage();
        const id = String(++serial);
        targets.set(id, page);
        await page.goto(url || 'https://mp.weixin.qq.com/s/fixture' + id);
        return page;
    }
    server.on('connection', socket => socket.on('message', async bytes => {
        const message = JSON.parse(bytes.toString());
        let result, error;
        try {
            if (message.method === 'Target.getTargets') {
                if (delayDiscovery) { delayDiscovery = false; return; }
                result = { targetInfos: [...targets].filter(([,p]) => !p.isClosed()).map(([targetId,p]) => ({targetId,type:'page',url:p.url()})) };
            } else if (message.method === 'Target.attachToTarget') {
                const page = targets.get(message.params.targetId);
                if (!page || page.isClosed()) throw Error('No target with given id found');
                const sessionId = randomUUID();
                sessions.set(sessionId, await context.newCDPSession(page));
                result = { sessionId };
            } else if (message.method === 'Target.detachFromTarget') {
                await sessions.get(message.params.sessionId)?.detach().catch(() => {});
                sessions.delete(message.params.sessionId);
                result = {};
            } else {
                const session = sessions.get(message.sessionId);
                if (!session) throw Error('Session with given id not found');
                result = await session.send(message.method, message.params);
            }
        } catch (e) { error = { code: -32000, message: e.message }; }
        // Match the research bridge's broadcast behavior, including concurrent restore clients.
        for (const client of server.clients) if (client.readyState === 1) client.send(JSON.stringify({id:message.id,...(error?{error}:{result})}));
    }));
    const preload = join(temp, 'redirect.cjs');
    await writeFile(preload, `const Original=globalThis.WebSocket;globalThis.WebSocket=class extends Original{constructor(url,...args){super(url==='ws://127.0.0.1:62000'?'ws://127.0.0.1:${server.address().port}':url,...args)}};`);
    const start = action => spawn(process.execPath, ['--require',preload,join(temp,'tools/FilterPages.mjs'),action], { windowsHide: true, stdio: ['ignore','pipe','pipe'] });
    const active = p => p.evaluate(() => !!document.querySelector('#we-adkiller-page-filter'));
    try {
        const first = await addPage();
        watch = start('watch');
        let errors = ''; watch.stderr.on('data',d => { errors += d; });
        watch.on('exit',code => { exit = code; });
        await until(() => active(first));
        const second = await addPage();
        await until(() => active(second));
        await first.reload();
        await until(() => active(first));
        await second.close();
        const mini = await addPage('https://servicewechat.com/wx71d589ea01ce3321/841/page-frame.html');
        await delay(700); // The page exists before its platform bridge is ready.
        await mini.evaluate(() => {
            globalThis.calls = 0;
            globalThis.WeixinJSBridge = { invoke(name, args, cb) {
                calls++;
                document.querySelector('.splash_ad_container').classList.remove('ad_visible');
                cb({ errMsg: 'closeSplashAd:ok' });
            } };
        });
        await until(() => mini.evaluate(() => globalThis.__weAdkillerSplashClose?.result === 'closeSplashAd:ok'));
        const other = await addPage('https://servicewechat.com/wx0000000000000000/841/page-frame.html');
        await delay(700);
        assert.equal(await mini.evaluate(() => calls), 1);
        assert.equal(await mini.locator('#loading_overlay').isVisible(), true);
        assert.equal(await other.evaluate(() => Object.hasOwn(globalThis, '__weAdkillerSplashClose')), false);
        assert.equal(exit, undefined, errors);
        restore = start('restore'); restore.on('exit',code => { restoreExit = code; });
        await until(() => exit !== undefined && restoreExit !== undefined);
        assert.equal(exit, 0, errors); assert.equal(restoreExit, 0);
        assert.equal(await active(first), false);
        assert.equal(await mini.evaluate(() => Object.hasOwn(globalThis, '__weAdkillerSplashClose')), false);
        await delay(1000);
        assert.equal(await active(first), false);
        console.log('PASS: waiting, initial/new page, reload, closed page, miniapp readiness/close/restore and allowlist, broadcast responses, stop without reapplication');
    } finally {
        if (watch && exit === undefined) watch.kill();
        if (restore && restoreExit === undefined) restore.kill();
        for (const client of server.clients) client.terminate();
        await new Promise(r => server.close(r));
        await browser.close();
    }
})().catch(error => { console.error(error); process.exitCode = 1; });
