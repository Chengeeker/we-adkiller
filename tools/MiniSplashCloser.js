(function (action) {
    'use strict';
    if (location.origin !== 'https://servicewechat.com' || !/^\/wx71d589ea01ce3321\/\d+\/page-frame\.html$/.test(location.pathname)) throw Error('Unsupported miniapp');
    if (!['apply', 'restore', 'status'].includes(action)) throw Error('Unknown action');
    const container = document.querySelector('body > #container');
    const key = '__weAdkillerSplashClose';
    let state = globalThis[key];
    if (state && state.owner !== 'we-adkiller') throw Error('State owned by another script');
    if (action === 'restore') {
        state?.stop();
        delete globalThis[key];
        state = null;
    } else if (action === 'apply' && !state) {
        if (!container?.querySelector(':scope > #page_stack') || typeof globalThis.WeixinJSBridge?.invoke !== 'function') throw Error('Miniapp not ready');
        const started = performance.now();
        let timer, watchdog;
        const observer = new MutationObserver(check);
        state = {
            owner: 'we-adkiller', armed: true, attempted: false, result: null, elapsedMs: null,
            stop() {
                observer.disconnect();
                clearTimeout(timer);
                clearTimeout(watchdog);
                state.armed = false;
            },
        };
        Object.defineProperty(globalThis, key, { value: state, configurable: true });
        function check() {
            const splash = container.querySelector(':scope > .splash_ad_container');
            if (splash) observer.observe(splash, { attributes: true, attributeFilter: ['class'] });
            if (state.attempted || !splash?.classList.contains('ad_visible')) return;
            state.attempted = true;
            state.elapsedMs = Math.round(performance.now() - started);
            observer.disconnect();
            clearTimeout(timer);
            watchdog = setTimeout(() => { state.result = 'callback timeout'; state.stop(); }, 2000);
            try {
                WeixinJSBridge.invoke('closeSplashAd', { source: 'launch', animated: false }, response => {
                    state.result = response?.errMsg === 'closeSplashAd:ok' ? 'closeSplashAd:ok' : 'close request rejected';
                    state.stop();
                });
            } catch { state.result = 'close request failed'; state.stop(); }
        }
        observer.observe(container, { childList: true });
        // shortcut: only the first startup splash is handled; revalidate lifecycle before supporting warm resumes.
        timer = setTimeout(() => { state.result = 'no splash in startup window'; state.stop(); }, 10000);
        check();
    }
    const splash = container?.querySelector(':scope > .splash_ad_container');
    return {
        kind: 'miniapp-splash', armed: !!state?.armed, attempted: !!state?.attempted,
        result: state?.result || null, elapsedMs: state?.elapsedMs ?? null,
        splashVisible: !!splash?.classList.contains('ad_visible'),
    };
})
