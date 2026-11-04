const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { resolve } = require('node:path');
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const source = readFileSync(resolve(__dirname, '../tools/PageFilter.js'), 'utf8');
const ad = '<iframe class="iframe_ad_container iframe_adv_ad_container" src="https://wxa.wxs.qq.com/tmpl/qg/base_tmpl.html?fixture=1"></iframe>';
const html = `<!doctype html><head><style>body{margin:0}mpcpc{display:block;height:138px}.mpda_bottom_container{height:157px}iframe{height:100%;border:0}#normal{height:900px}</style></head><body>
<div id="js_content"><p>Normal article with the word 广告</p><div id="normal"><img alt="normal"></div><mpcpc>${ad}</mpcpc><mpcpc>${ad}</mpcpc><mpcpc id="ordinary"><iframe src="https://example.test/video"></iframe></mpcpc></div>
<div id="page_bottom_area"><div class="mpda_bottom_container">${ad}</div><div id="comments">Comments</div></div>
<div class="mpda_bottom_container" id="outside">${ad}</div></body>`;
(async () => {
    const browser = await chromium.launch({ channel: process.env.TEST_BROWSER || 'msedge', headless: true });
    try {
        const page = await browser.newPage();
        await page.route('**/*', route => route.fulfill({ contentType: 'text/html', body: route.request().isNavigationRequest() && route.request().frame() === page.mainFrame() ? html : '' }));
        await page.goto('https://mp.weixin.qq.com/s/fixture');
        const run = action => page.evaluate(`(${source})(${JSON.stringify(action)})`);
        const original = await page.locator('#js_content').innerHTML();
        const baseline = await run('status');
        assert.equal(baseline.matched, 3);
        assert.equal(baseline.hidden, 0);
        const applied = await run('apply');
        assert.equal(applied.hidden, 3);
        assert.equal(baseline.scrollHeight - applied.scrollHeight, 433);
        assert.equal(await page.locator('#js_content').innerHTML(), original);
        assert(await page.locator('#ordinary').isVisible());
        assert(await page.locator('#outside').isVisible());
        assert(await page.locator('#comments').isVisible());
        await run('apply');
        assert.equal(await page.locator('#we-adkiller-page-filter').count(), 1);
        await page.locator('#we-adkiller-page-filter').evaluate(e => {e.textContent = '/* old rule */';});
        assert.equal((await run('apply')).hidden, 3);
        await page.evaluate(ad => {
            const list = document.createElement('ul');
            list.id = 'fixture-comments';
            list.innerHTML = `<li id="cidad_comment_constant_key" class="js_comment_item cidad_comment_constant_key"><div class="comment-ad-container"><div class="discuss_media">${ad}</div></div></li><li id="ordinary-comment" class="js_comment_item">广告 is an ordinary comment</li>`;
            document.getElementById('page_bottom_area').appendChild(list);
        }, ad);
        assert.equal((await run('status')).hidden, 4);
        assert(await page.locator('#ordinary-comment').isVisible());
        await page.locator('#fixture-comments').evaluate(e => e.remove());
        await page.evaluate(ad => {
            const element = document.createElement('mpcpc');
            element.innerHTML = ad;
            element.id = 'late';
            document.getElementById('js_content').appendChild(element);
        }, ad);
        assert.equal((await run('status')).hidden, 4);
        const restored = await run('restore');
        assert.equal(restored.hidden, 0);
        assert.equal(restored.active, false);
        assert(await page.locator('#late').isVisible());
        await page.locator('#late').evaluate(e => e.remove());
        assert.equal((await run('status')).scrollHeight, baseline.scrollHeight);
        await page.goto('https://example.test/s/fixture');
        await assert.rejects(run('apply'), /Unsupported page/);
        await page.goto('https://mp.weixin.qq.com/s/fixture');
        await assert.rejects(run('unknown'), /Unknown action/);
        await page.evaluate(() => { const element = document.createElement('div'); element.id = 'we-adkiller-page-filter'; document.body.appendChild(element); });
        await assert.rejects(run('restore'), /belongs to another element/);
        await page.setContent('<div class="horizon-msg-card-wrap js_msg_card_item" data-viewtype="4" data-title="广告">ad</div><div id="normal-card" class="horizon-msg-card-wrap js_msg_card_item" data-viewtype="1" data-title="广告">normal</div><div class="horizon-msg-card-wrap js_msg_card_item" data-viewtype="4" data-title="article">normal</div><div class="other" data-viewtype="4" data-title="广告">normal</div>');
        const subscription = action => page.evaluate(({ source, action }) => {
            const filter = new Function('location', `return ${source}`)({protocol:'weixin:',host:'resourceid',pathname:'/SubscriptionDisorder/disorder.html',origin:'null'});
            return filter(action);
        }, { source, action });
        assert.equal((await subscription('apply')).hidden, 1);
        assert(await page.locator('#normal-card').isVisible());
        assert.equal((await subscription('restore')).hidden, 0);
        console.log('PASS: article matching, layout collapse, DOM preservation, late ads, idempotence, restore, URL guard, action guard, ID collision, subscription markers');
    } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
