(function (action) {
    'use strict';
    const styleId = 'we-adkiller-page-filter';
    const article = location.origin === 'https://mp.weixin.qq.com' &&
        (location.pathname === '/s' || location.pathname.startsWith('/s/')) &&
        document.getElementById('js_content');
    const subscription = location.protocol === 'weixin:' && location.host === 'resourceid' &&
        location.pathname === '/SubscriptionDisorder/disorder.html';
    if (!article && !subscription) throw new Error('Unsupported page');
    if (!['apply', 'restore', 'status'].includes(action)) throw new Error('Unknown action');
    if (!CSS.supports('selector(:has(*))')) throw new Error('CSS :has is unavailable');
    const source = 'https://wxa.wxs.qq.com/tmpl/qg/base_tmpl.html';
    const frame = `iframe.iframe_ad_container.iframe_adv_ad_container:is([src="${source}"],[src^="${source}?"])`;
    const selector = article
        ? `#js_content mpcpc:has(> ${frame}),#page_bottom_area .mpda_bottom_container:has(> ${frame}),li#cidad_comment_constant_key.js_comment_item.cidad_comment_constant_key:has(> .comment-ad-container > .discuss_media > ${frame})`
        : '.horizon-msg-card-wrap.js_msg_card_item[data-viewtype="4"][data-title="广告"]';
    let style = document.getElementById(styleId);
    if (style && (style.tagName !== 'STYLE' || style.dataset.owner !== 'we-adkiller')) {
        throw new Error('Style ID belongs to another element');
    }
    if (action === 'restore') style?.remove();
    if (action === 'apply') {
        if (!style) {
            style = document.createElement('style');
            style.id = styleId;
            style.dataset.owner = 'we-adkiller';
            document.head.appendChild(style);
        }
        const css = `${selector}{display:none!important}`;
        if (style.textContent !== css) style.textContent = css;
    }
    const matches = [...document.querySelectorAll(selector)];
    return {
        kind: article ? 'article' : 'subscription',
        active: !!document.getElementById(styleId),
        matched: matches.length,
        hidden: matches.filter(e => getComputedStyle(e).display === 'none').length,
        articleCharacters: article ? article.textContent.length : null,
        articleImages: article ? article.querySelectorAll('img').length : null,
        scrollHeight: document.scrollingElement.scrollHeight,
        containers: matches.map(e => ({tag: e.tagName, height: e.getBoundingClientRect().height})),
    };
})
