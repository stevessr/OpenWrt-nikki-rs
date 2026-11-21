'use strict';
'require view';
'require form';
'require uci';
'require ui';
'require poll';
'require tools.nikki-rs as nikki';
'require tools.nikki-cron as cron';

function renderCoreStatus(info) {
    const lines = (info || '').split('\n');
    const kv = {};
    let versionLine = '';
    lines.forEach(function (line) {
        const m = line.match(/^([a-z_-]+)=(.*)$/);
        if (m) kv[m[1]] = m[2];
        else if (/^clash-rs /.test(line)) versionLine = line;
    });
    const version = (versionLine.match(/^clash-rs (\S+)/) || [])[1] || '-';
    const platform = (versionLine.match(/\S+\/(\S+)/) || [])[1] || '';
    const features = (versionLine.match(/features: (.*)$/) || [])[1] || '';
    const esc = function (s) { return E('span', {}, s || ''); };
    const stateText = { success: _('Last operation succeeded'), running: _('Operation in progress'), failed: _('Last operation failed') };
    const state = kv.state ? (stateText[kv.state] || kv.state) : '-';
    const opText = { update: _('Install / Update Core'), rollback: _('Rollback Core') };
    const fmtTime = function (sec) {
        const n = parseInt(sec, 10);
        return (n > 0) ? new Date(n * 1000).toLocaleString() : '-';
    };
    const duration = (parseInt(kv.started, 10) > 0 && parseInt(kv.finished, 10) > 0)
        ? Math.max(0, parseInt(kv.finished, 10) - parseInt(kv.started, 10)) + 's' : '-';
    const rows = [
        [_('Source'), kv.origin === 'override' ? _('Independently managed core') + ' (/etc/nikki-rs/core/clash-rs)' : _('Firmware packaged core') + ' (/usr/bin/clash-rs)'],
        [_('Core Version'), version + (platform ? ' (' + platform + ')' : '')],
        [_('Core Variant'), kv.variant || '-'],
        [_('Release Tag'), kv.tag || '-'],
        [_('State'), state],
        [_('Last operation'), kv.operation ? (opText[kv.operation] || kv.operation) : '-'],
        [_('Started'), fmtTime(kv.started)],
        [_('Finished'), fmtTime(kv.finished)],
        [_('Duration'), duration]
    ];
    const table = E('table', { 'class': 'table', 'style': 'width:100%;max-width:640px' },
        rows.map(function (row) {
            return E('tr', {}, [E('td', { 'style': 'width:11em;color:var(--muted-color,#666)' }, row[0]), E('td', {}, row[1])]);
        }));
    const details = E('details', { 'style': 'margin-top:.5em' }, [
        E('summary', {}, _('Raw core-manager output')),
        E('pre', { style: 'white-space:pre-wrap;overflow-wrap:anywhere;margin:.4em 0 0' }, info)
    ]);
    if (features)
        table.appendChild(E('tr', {}, [E('td', { 'style': 'width:11em;color:var(--muted-color,#666)' }, _('Core features')), E('td', {}, esc(features))]));
    return E('div', {}, [table, details]);
}

return view.extend({
    load: function () {
        return Promise.all([uci.load('nikki-rs'), nikki.coreStatus()]);
    },
    render: function (data) {
        if (!uci.get('nikki-rs', 'core_update'))
            uci.add('nikki-rs', 'core_update', 'core_update');
        const status = renderCoreStatus(data[1].info || '');
        const log = E('pre', {style:'white-space:pre-wrap;overflow-wrap:anywhere;max-height:24em;overflow:auto'}, data[1].log || _('No update log yet.'));
        const feedback = E('p', {'role':'status'}, '');
        let running = !!data[1].running;
        const buttons = [];
        const busy = function (value) {
            running = value;
            buttons.forEach(function (button) { button.disabled = value; });
        };
        const refresh = function () {
            return nikki.coreStatus().then(function (result) {
                status.textContent = result.info || '';
                log.textContent = result.log || _('No update log yet.');
                const wasRunning = running;
                busy(!!result.running);
                if (wasRunning && !result.running)
                    feedback.textContent = /state=success/.test(result.info || '') ? _('Core operation completed.') :
                        _('Core operation failed. See the update log below.');
            }).catch(function (error) { feedback.textContent = String(error); });
        };
        const m = new form.Map('nikki-rs', _('Core Management'),
            _('Update clash-rs independently of the firmware package. The packaged core is kept as a fallback. An upgrade tests the new core before activation and restores the old version if the running service fails to restart.'));
        const s = m.section(form.NamedSection, 'core_update', 'core_update', _('Core Update'));
        let o = s.option(form.ListValue, 'variant', _('Core Variant'));
        o.value('minimal', _('Minimal (low memory)'));
        o.value('standard', _('Standard (more protocols)'));
        o.default = 'minimal'; o.rmempty = false;
        o = s.option(form.ListValue, 'repo', _('Core Repository'));
        o.value('stevessr/openwrt-nikki-rs', _('stevessr fork (default)'));
        o.value('CHKayanami/clash-rs', _('Upstream (CHKayanami)'));
        o.default = 'stevessr/openwrt-nikki-rs'; o.rmempty = false;
        o.description = _('Update and check follow the selected repository. The stevessr fork serves the core from its nightly install archive; the upstream repo serves standalone core tarballs.');
        o = s.option(form.Value, 'tag', _('Release Tag'));
        o.default = 'latest'; o.rmempty = false;
        o.validate = function (_, value) {
            return /^(latest|v[A-Za-z0-9._-]+)$/.test(value) || _('Enter latest or an exact release tag starting with v.');
        };
        o.description = _('Use latest or an exact release tag. Downloads try the local proxy first, then a direct connection.');
        o = s.option(form.Flag, 'auto_update', _('Automatic Core Update'));
        o.default = '0'; o.rmempty = false;
        o = s.option(form.Value, 'cron', _('Update Schedule (cron)'));
        o.default = '15 4 * * 0'; o.validate = cron.validate;
        o.depends('auto_update', '1'); o.rmempty = false;
        const start = function (rollback, tagOverride) {
            busy(true);
            feedback.textContent = _('Starting core operation…');
            const variant = m.lookupOption('variant', 'core_update')[0].formvalue('core_update') || 'minimal';
            const repo = m.lookupOption('repo', 'core_update')[0].formvalue('core_update') || '';
            const tag = tagOverride || (m.lookupOption('tag', 'core_update')[0].formvalue('core_update') || 'latest');
            if (!/^(latest|v[A-Za-z0-9._-]+)$/.test(tag)) {
                busy(false); feedback.textContent = _('Invalid release tag'); return;
            }
            return (rollback ? nikki.coreRollback() : nikki.coreUpdate(variant, tag, repo)).then(function (result) {
                if (!result.success) {
                    busy(false);
                    feedback.textContent = result.error || _('Could not start core operation. Another operation may be running.');
                } else feedback.textContent = _('Core operation running. Progress and download errors appear below.');
                return refresh();
            }).catch(function (error) { busy(false); feedback.textContent = String(error); });
        };
        const check = E('button', {'class':'btn cbi-button-action','type':'button','click':function () {
            busy(true);
            feedback.textContent = _('Checking for updates…');
            const variant = m.lookupOption('variant', 'core_update')[0].formvalue('core_update') || 'minimal';
            const repo = m.lookupOption('repo', 'core_update')[0].formvalue('core_update') || '';
            return nikki.coreCheckUpdate(variant, repo).then(function (result) {
                busy(false);
                if (!result.success) {
                    feedback.textContent = result.error || _('Update check failed');
                    return;
                }
                const cur = result.installed_tag || '-';
                const latest = result.latest_tag || '-';
                if (result.update_available === '1') {
                    feedback.textContent = _('Update available') + ': ' + latest + ' (' + _('current') + ' ' + cur + ')';
                    const body = [
                        E('p', {}, _('Repository') + ': ' + (result.repo || repo)),
                        E('p', {}, _('Current version') + ': ' + cur + ' · ' + _('Latest release') + ': ' + latest)
                    ];
                    if (result.asset_available !== '1')
                        body.push(E('p', { 'class': 'alert-message warning' },
                            _('This release has no prebuilt asset for the selected variant and architecture.')));
                    body.push(E('div', { 'class': 'right' }, [
                        E('button', { 'type': 'button', 'class': 'btn cbi-button-positive', 'click': function () { ui.hideModal(); start(false, latest); } }, _('Install %s').format(latest)),
                        E('button', { 'type': 'button', 'class': 'btn', 'click': ui.hideModal }, _('Close'))
                    ]));
                    ui.showModal(_('Update check'), body);
                } else {
                    feedback.textContent = _('Already up to date') + ' (' + cur + ')';
                }
            }).catch(function (error) { busy(false); feedback.textContent = String(error); });
        }}, _('Check for updates'));
        const update = E('button', {'class':'btn cbi-button-positive','type':'button','click':function () { return start(false); }}, _('Install / Update Core'));
        const rollback = E('button', {'class':'btn cbi-button-negative','type':'button','click':function () { return start(true); }}, _('Rollback Core'));
        const reload = E('button', {'class':'btn','type':'button','click':refresh}, _('Refresh status'));
        buttons.push(update, rollback, check); busy(running);
        poll.add(refresh, 3);
        return m.render().then(function (node) {
            node.appendChild(E('section', {'class':'cbi-section'}, [
                E('h3', {}, _('Current Core')), status,
                E('div', {style:'display:flex;gap:.6em;flex-wrap:wrap'}, [update, rollback, check, reload]),
                feedback, E('h3', {}, _('Update log')), log
            ]));
            return node;
        });
    }
});
