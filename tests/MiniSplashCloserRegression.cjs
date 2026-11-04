const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const { readFileSync } = require('node:fs');
const { resolve } = require('node:path');
const assert = require('node:assert/strict');
const source = readFileSync(resolve(__dirname, '../tools/MiniSplashCloser.js'), 'utf8');

(async () => {
    const browser = await chromium.launch({ channel: process.env.TEST_BROWSER || 'msedge', headless: true });
    try {
        const page = await browser.newPage();
        await page.route('**/*', r => r.fulfill({ contentType: 'text/html', body: '<div id="container"><div id="page_stack"><button>Content</button></div><div id="loading_overlay">Loading</div><div class="splash_ad_container"><div wmpf-root></div></div></div>' }));
        await page.goto('https://servicewechat.com/wx71d589ea01ce3321/841/page-frame.html');
        const run = action => page.evaluate(`(${source})(${JSON.stringify(action)})`);
        await assert.rejects(run('apply'), /Miniapp not ready/);
        await page.evaluate(() => {
            globalThis.calls = [];
            globalThis.WeixinJSBridge = { invoke(name, args, cb) {
                calls.push({ name, args });
                document.querySelector('.splash_ad_container').classList.remove('ad_visible');
                cb({ errMsg: 'closeSplashAd:ok' });
            } };
        });
        const content = await page.locator('#page_stack').innerHTML();
        assert.equal((await run('apply')).attempted, false);
        await page.evaluate(() => document.querySelector('.splash_ad_container').classList.add('ad_visible'));
        await page.waitForFunction(() => globalThis.__weAdkillerSplashClose.result === 'closeSplashAd:ok');
        assert.deepEqual(await page.evaluate(() => calls), [{ name: 'closeSplashAd', args: { source: 'launch', animated: false } }]);
        assert.equal(await page.locator('#page_stack').innerHTML(), content);
        assert.equal(await page.locator('#loading_overlay').isVisible(), true);
        await page.evaluate(() => document.querySelector('.splash_ad_container').classList.add('ad_visible'));
        await run('apply');
        assert.equal(await page.evaluate(() => calls.length), 1);
        await assert.rejects(run('invalid'), /Unknown action/);
        await run('restore');
        assert.equal(await page.evaluate(() => Object.hasOwn(globalThis, '__weAdkillerSplashClose')), false);

        await page.evaluate(() => { WeixinJSBridge.invoke = () => {}; });
        await run('apply');
        await page.waitForFunction(() => globalThis.__weAdkillerSplashClose.result === 'callback timeout');
        assert.equal((await run('status')).armed, false);
        await run('restore');

        await page.evaluate(() => document.querySelector('.splash_ad_container').classList.remove('ad_visible'));
        await run('apply');
        await page.evaluate(() => { delete globalThis.WeixinJSBridge; });
        await run('restore'); // Teardown must work even if the platform bridge disappeared.
        await page.evaluate(() => document.querySelector('.splash_ad_container').classList.add('ad_visible'));
        assert.equal(await page.evaluate(() => Object.hasOwn(globalThis, '__weAdkillerSplashClose')), false);
        await page.evaluate(() => { globalThis.__weAdkillerSplashClose = { owner: 'other' }; });
        await assert.rejects(run('restore'), /State owned by another script/);
        await page.goto('https://servicewechat.com/wx0000000000000000/841/page-frame.html');
        await assert.rejects(run('apply'), /Unsupported miniapp/);
        console.log('PASS: normal close, unchanged content/loading, one attempt, timeout, teardown without bridge, ownership and app guards (synthetic only)');
    } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
