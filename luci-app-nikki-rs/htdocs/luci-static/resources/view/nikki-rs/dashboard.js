'use strict';
'require view';
'require ui';
'require tools.nikki-rs as nikki';

/*
 * Embedded clash-style dashboard for the clash-rs core.
 *
 * The core exposes its own REST API (external-controller) with permissive
 * CORS headers and, when compiled with the "dashboard" feature, serves a
 * bundled single-page dashboard under /ui/. We embed that page in an
 * iframe and hand over host/port/secret through the query string, which
 * the bundled dashboard reads on boot (secret, host, port parameters).
 */

function buildFrameUrl(apiListen, apiSecret) {
    const listen = String(apiListen || '');
    const port = listen.substring(listen.lastIndexOf(':') + 1);
    if (!port || !/^[0-9]+$/.test(port))
        return null;

    const host = window.location.hostname;
    const params = new URLSearchParams({
        hostname: host,
        host: host,
        port: port,
        secret: apiSecret || ''
    });
    return 'http://' + host + ':' + port + '/ui/?' + params.toString();
}

return view.extend({
    load: function () {
        return Promise.all([
            nikki.profile({
                'external-controller': null,
                'secret': null
            }),
            nikki.status()
        ]);
    },

    render: function (data) {
        const profile = data[0] || {};
        const status = data[1];
        const running = status === true || (status && status.running === true);
        const children = [];

        const apiListen = profile['external-controller'];
        const apiSecret = profile['secret'] || '';

        if (!running) {
            children.push(E('div', { 'class': 'alert alert-warning' },
                _('The clash-rs core is not running. Start it under App Config to use the dashboard.')));
        }

        if (!apiListen) {
            children.push(E('div', { 'class': 'alert alert-warning' },
                _('No external-controller is configured. Enable the clash API (API Listen) in the Mixin settings to use the dashboard.')));
        } else {
            const frameUrl = buildFrameUrl(apiListen, apiSecret);

            children.push(E('div', { 'class': 'cbi-map-descr' }, [
                _('Embedded clash-rs dashboard: live traffic, connections and logs served directly by the core API. '),
                frameUrl ? E('a', {
                    'href': frameUrl,
                    'target': '_blank',
                    'rel': 'noopener noreferrer'
                }, _('Open in a new tab')) : E('span', {}, '')
            ]));

            if (frameUrl) {
                const frame = E('iframe', {
                    'src': frameUrl,
                    'style': 'width:100%;height:calc(100vh - 190px);min-height:540px;border:1px solid var(--border-color, #ddd);border-radius:6px;background:#fff;'
                });
                children.push(frame);
            } else {
                children.push(E('div', { 'class': 'alert alert-error' },
                    _('Could not parse the API listen address (%s).').format(apiListen || '')));
            }
        }

        return E('div', {}, [
            E('h2', {}, _('Clash Dashboard')),
            E('div', { 'class': 'cbi-map' }, children)
        ]);
    },

    handleSaveApply: null,
    handleSave: null,
    handleReset: null
});
