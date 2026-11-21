'use strict';
'require view';
'require ui';
'require tools.nikki-rs as nikki';
'require tools.nikki-diff as diff';

const modules = [
    {
        id: "general",
        label: _('General'),
        hint: _('Log level, mode, ports, IPv6 and general Clash options'),
        paras: [
                "本模块对应 clash-rs 的通用顶层配置（general），保存后会与订阅生成的配置做深度合并，同名键以本模块为准。可用于调整运行模式、并发与延迟统计等全局行为。",
                "常用键：mode（rule=按规则分流 / global=全部走代理 / direct=全部直连）、log-level（silent/error/warning/info/debug）、tcp-concurrent（TCP 并发连接竞速，提升建连速度）、unified-delay（统一延迟显示，扣除协议握手差值）、keep-alive-interval（长连接保活秒数）。"
        ],
        example: "mode: rule\nlog-level: warning\nipv6: true\ntcp-concurrent: true\nunified-delay: true\nkeep-alive-interval: 30"
    },
    {
        id: "dns",
        label: _('DNS'),
        hint: _('Legacy DNS, Fake IP, policy and upstreams'),
        paras: [
                "传统 DNS 引擎（dns: 块）。enhanced-mode 有两种：redir-host 返回真实 IP（兼容性好，依赖规则按域名分流）；fake-ip 返回虚拟 IP（路由更精准，但部分 App 对 fake-ip 敏感，需用 fake-ip-filter 排除）。",
                "nameserver 支持 UDP / TCP / DoT(tls://) / DoH(https://) 四种协议；default-nameserver 必须是纯 IP，用于引导解析其它 nameserver 的域名；nameserver-policy 可按 geosite/域名把指定域名的解析指到专用 DNS。",
                "重要：如果开启了 DNS2（clash-rs 新引擎），传统 dns: 块会被完全接管，本模块不再生效。两者二选一即可。"
        ],
        example: "dns:\n  enable: true\n  listen: '[::]:1053'\n  enhanced-mode: redir-host\n  default-nameserver: [223.5.5.5, 119.29.29.29]\n  nameserver:\n    - https://dns.alidns.com/dns-query\n    - tls://223.5.5.5:853\n  nameserver-policy:\n    'geosite:cn': [223.5.5.5, 119.29.29.29]\n  fake-ip-filter:\n    - '*.lan'\n    - '+.local'"
    },
    {
        id: "dns2",
        label: _('DNS2'),
        hint: _('Tagged upstream pools and DNS2 request/response routing'),
        paras: [
                "DNS2 是 clash-rs 全新的 DNS 路由子系统：标签化上游池（upstreams）+ 请求/响应两阶段路由规则。启用后完全接管传统 dns: 块，优先级更高。",
                "upstreams 三种类型：remote（UDP/DoT/DoH 上游，可用 proxy 绑定出站节点实现“DNS 也走代理”，可用 client-subnet 指定 ECS 子网）、local（本机系统解析器）、fakeip（虚拟 IP 池，inet4-range / inet6-range / ttl）。",
                "routing.request 是有序规则列表，从上到下匹配，可用条件：domain、rule-set、query-type、source-ip-cidr，支持 invert 反选；命中后 upstream: 指向上游 tag，或 action: reject + reject-code: nxdomain 拦截广告域名；最后一条写 { fallback: ... } 作为兜底。routing.response 可按返回结果二次路由（如命中污染网段时换干净上游重查）。",
                "提示：LuCI 的 Mixin Config 已有图形化 DNS2 设置页（上游、Fake-IP、路由规则都在那里配置），本模块适合写图形界面覆盖不到的高级字段。注意 dns2: 是整块覆盖，不与 mixin 深度合并。完整字段参考 clash-rs-alpha 文档 DNS2 章节。"
        ],
        example: "dns2:\n  enable: true\n  listen: '[::]:1053'\n  ipv6: true\n  use-hosts: true\n  default-nameserver: [223.5.5.5, 119.29.29.29]\n  optimistic-cache-ttl: 300        # 乐观缓存最小 TTL（秒），弱网下提升命中率\n  stale-cache-retention: 3600      # 过期缓存保留 1 小时，上游故障时兜底\n  upstreams:\n    - tag: direct-dns\n      type: remote\n      server: [223.5.5.5, 119.29.29.29]\n    - tag: proxy-dns\n      type: remote\n      server: ['https://1.1.1.1/dns-query']\n      proxy: 自动选择              # DNS 查询本身走代理（detour）\n    - tag: fakeip\n      type: fakeip\n      inet4-range: 198.18.0.1/16\n      inet6-range: fc00::/18\n      ttl: 1\n  routing:\n    request:\n      - rule-set: [ads]           # 需先在 rule-providers 里定义 ads\n        action: reject\n        reject-code: nxdomain\n      - domain: ['+.cn', '+.qq.com']\n        upstream: direct-dns\n      - fallback: direct-dns      # 兜底，必须是最后一条"
    },
    {
        id: "proxy-groups",
        label: _('Proxy Groups'),
        hint: _('Prepend custom selector or test groups without editing a subscription'),
        paras: [
                "本模块中的 nikki-proxy-groups 列表会【前置】到生效配置的 proxy-groups 之前——你的自定义组排在订阅组前面，优先被看到和被引用；订阅原有组保持不变。",
                "组名/节点名必须与生效配置里已有名称匹配（例如引用订阅里的“自动选择”组），否则核心会因找不到节点而启动失败。可用“诊断有效配置”按钮核对现有名称。",
                "常用 type：select（手动选择）、url-test（自动测速，需 url + interval）、fallback（故障转移）、load-balance（负载均衡）。"
        ],
        example: "nikki-proxy-groups:\n  - name: 手动选择\n    type: select\n    proxies:\n      - 自动选择        # 引用订阅已有的组\n      - DIRECT\n  - name: AI服务\n    type: select\n    proxies:\n      - 手动选择\n      - 自动选择"
    },
    {
        id: "proxy-providers",
        label: _('Proxy Providers'),
        hint: _('Generic local or remote proxy provider mappings; no vendor-specific integrations'),
        paras: [
                "代理提供者：把额外的机场订阅或本地节点文件作为独立数据源引入，支持定时自动更新、正则过滤（filter）与健康检查。引入后可在 proxy-groups 里用 use: [提供者名] 引用其节点。",
                "type: http 为远程订阅（url + interval + path 缓存路径，proxy 可指定下载订阅走哪个出站）；type: file 为本地文件。health-check 建议开启，自动剔除失效节点。"
        ],
        example: "proxy-providers:\n  backup-sub:\n    type: http\n    url: 'https://example.com/api/v1/client/subscribe?token=xxx'\n    interval: 86400\n    path: ./providers/backup-sub.yaml\n    proxy: DIRECT\n    health-check:\n      enable: true\n      url: 'http://www.gstatic.com/generate_204'\n      interval: 600"
    },
    {
        id: "rule-providers",
        label: _('Rule Providers'),
        hint: _('Rule-set endpoints, behavior, format and refresh settings'),
        paras: [
                "规则提供者：引入外部规则集。二进制 mrs 格式体积小、加载快，官方推荐；也支持 yaml / text。behavior 决定规则集类型：domain（域名）、ipcidr（IP 段）、classical（混合）。",
                "引入后可在 rules 里用 RULE-SET,名称,策略 引用，也可在 DNS2 的 routing.request 里用 rule-set: [名称] 引用。本路由器的 Mixin Config 已内置 ads、geosite-cn 等 mrs 规则集，可在“诊断有效配置”里查看名称。",
                "官方不推荐使用全量 geosite.dat / mmdb 大文件：按需引入 mrs 切片体积小、启动快、内存占用低。"
        ],
        example: "rule-providers:\n  github-加速:\n    type: http\n    behavior: domain\n    format: mrs\n    url: 'https://github.com/MetaCubeX/meta-rules-dat/raw/meta/geo-lite/geosite/github.mrs'\n    interval: 86400\n    path: ./rule/github.mrs\n    proxy: DIRECT"
    },
    {
        id: "listeners",
        label: _('Listeners'),
        hint: _('HTTP, SOCKS, mixed, redirect, TProxy and other inbound listeners'),
        paras: [
                "入站监听器：让 clash-rs 额外监听端口，供本机或局域网设备以 HTTP/SOCKS 代理方式接入，或做透明代理、固定目标隧道。",
                "type 支持：http、socks、mixed（混合）、tproxy、redir（透明代理）、tunnel（固定目标转发，需 network 与 target）、shadowsocks / anytls（服务端入站）。",
                "注意：nikki-rs 自身通过 UCI 管理名为 tproxy-in / mixed-in 的内置监听器（端口在 Mixin Config 里配置）。不要重复使用这些名字，避免冲突。"
        ],
        example: "listeners:\n  - name: extra-mixed\n    type: mixed\n    listen: 0.0.0.0\n    port: 7893\n    udp: true\n  - name: dns-tunnel\n    type: tunnel\n    listen: 127.0.0.1\n    port: 7900\n    network: [tcp, udp]\n    target: '223.5.5.5:53'"
    },
    {
        id: "inbound-providers",
        label: _('Inbound Providers'),
        hint: _('Dynamic inbound listener providers (clash-rs extension)'),
        paras: [
                "动态监听器提供者（clash-rs 扩展）：当需要大量动态生成的监听端口时，从本地文件或远程订阅集中加载 listeners 列表，用法与 proxy-providers 相同。",
                "type: http（url + interval + path）或 type: file（本地文件 + interval 轮询检查）。提供者文件内容是一个 listeners 列表。"
        ],
        example: "inbound-providers:\n  remote-inbounds:\n    type: http\n    url: 'https://example.com/api/listeners.yaml'\n    interval: 86400\n    path: ./providers/listeners.yaml\n  local-inbounds:\n    type: file\n    path: ./listeners.yaml\n    interval: 3600"
    },
    {
        id: "hosts",
        label: _('Hosts'),
        hint: _('Static hosts mapping and DNS host overrides'),
        paras: [
                "静态 hosts 映射：把域名固定解析到指定 IP，优先于所有 DNS 上游查询（DNS2 需 use-hosts: true，默认开启）。支持单 IP 或 IP 列表，也支持通配符域名。",
                "典型用途：给内网设备固定域名、屏蔽广告域名（指向 0.0.0.0）、修正被污染域名的解析。"
        ],
        example: "hosts:\n  'router.lan': 192.168.1.1\n  'nas.lan': 192.168.1.10\n  '+.ads.example.com': 0.0.0.0"
    },
    {
        id: "geodata",
        label: _('Geo / Databases'),
        hint: _('GeoIP, Geosite and geodata path settings'),
        paras: [
                "Geo 数据与缓存设置。官方强烈建议不使用全量 geosite.dat / Country.mmdb（体积大、启动慢、内存占用高），而是用 rule-providers 按需引入 mrs 切片。",
                "若确需 GEOIP / GEOSITE 规则：clash-rs 不自带数据库，必须显式指定数据文件路径与下载地址（mmdb / mmdb-download-url / geosite / geosite-download-url / asn-mmdb / asn-mmdb-download-url），否则 GEOSITE 规则直接降级为 REJECT、GEOIP 永远匹配失败。",
                "profile: 块控制节点选择的持久化（store-selected: true 时重启后保持手动选择的节点）与 Fake-IP 映射持久化（store-fake-ip: true 可避免重启后首次连接断流）。"
        ],
        example: "profile:\n  store-selected: true\n  store-fake-ip: true\n# 兼容模式（不推荐）：\n# mmdb: Country.mmdb\n# mmdb-download-url: 'https://github.com/Loyalsoldier/geoip/releases/download/latest/Country.mmdb'"
    },
    {
        id: "rules",
        label: _('Rules'),
        hint: _('Ordered priority rules (nikki-rules prepends to subscription rules)'),
        paras: [
                "分流规则：本模块的 nikki-rules 列表会【前置】到生效配置的 rules 之前，因此优先级高于订阅自带规则——适合放“最想先命中”的规则（广告拦截、内网直连、下载器直连等）。订阅的 MATCH 兜底规则保持在末尾。",
                "规则语法：类型,匹配值,出站[,可选标志]。常用类型：DOMAIN / DOMAIN-SUFFIX / DOMAIN-KEYWORD / DOMAIN-REGEX、IP-CIDR(6)、GEOIP（加 no-resolve 避免触发 DNS 解析）、PROCESS-NAME（需开启进程匹配）、RULE-SET（引用 rule-providers）、DST-PORT、MATCH（兜底）。出站目标：节点名、策略组名、DIRECT、REJECT。",
                "规则自上而下逐条匹配，命中即停。保存后用“预览路由规则”查看合并后的完整顺序，用“诊断有效配置”检查重复规则。"
        ],
        example: "nikki-rules:\n  - DOMAIN-SUFFIX,steamcontent.com,DIRECT\n  - PROCESS-NAME,qbittorrent,DIRECT\n  - DST-PORT,25,REJECT\n  - RULE-SET,github-加速,手动选择   # 需先在 rule-providers 定义\n  - GEOIP,CN,DIRECT,no-resolve"
    },
    {
        id: "tun",
        label: _('TUN'),
        hint: _('TUN properties; router-managed routing flags are enforced on startup'),
        paras: [
                "TUN 虚拟网卡接管：无需逐个应用配置代理即可接管设备全部流量。enable 开启后 clash-rs 创建虚拟网卡并接管系统路由。",
                "stack 选择协议栈：system（稳定兼容）、gvisor（兼容性更好）、mixed（TCP 用 system / UDP 用 gvisor）。dns-hijack 可劫持指定端口的 DNS 请求。",
                "注意：nikki-rs 启动流程会强制管理部分路由标志（auto-route 等），防火墙由 LuCI 侧统一接管；eBPF 代理与 TUN 互斥，同时开启时以 eBPF 为准（启动时自动禁用 TUN）。"
        ],
        example: "tun:\n  enable: true\n  stack: mixed\n  'dns-hijack':\n    - any:53\n  auto-detect-interface: true"
    },
    {
        id: "sniffer",
        label: _('Sniffer'),
        hint: _('HTTP, TLS and QUIC sniffing settings'),
        paras: [
                "域名嗅探：从 TLS ClientHello / HTTP Host / QUIC 握手中嗅探真实域名，用于透明代理场景下“IP 连接也能按域名分流”，以及修正 fake-ip 环境下的域名还原。",
                "sniff 按协议配置端口段；override-destination 开启后把连接目标重写为嗅探到的域名（可能影响证书强校验的 App）；force-domain 强制嗅探、skip-domain 跳过嗅探（如 'Mijia Cloud' 这类嗅探会导致校验失败的设备）。"
        ],
        example: "sniffer:\n  enable: true\n  sniff:\n    HTTP:\n      ports: [80, 8080-8880]\n    TLS:\n      ports: [443, 8443]\n    QUIC:\n      ports: [443]\n  force-domain:\n    - '+.v2ex.com'\n  skip-domain:\n    - 'Mijia Cloud'"
    },
    {
        id: "custom",
        label: _('Custom YAML'),
        hint: _('Other advanced clash-rs options'),
        paras: [
                "自由 YAML：不在上述模块中的 clash-rs 顶层字段放这里。本模块在所有模块之后加载，同名键拥有最高优先级。",
                "经验法则：能用 rules / nikki-proxies / nikki-proxy-groups 前置机制的，优先用对应模块；普通键值对直接覆盖当前值。用“预览合并配置”确认最终结果，用“使用已安装核心测试”做运行时校验。",
                "external-controller、端口、TUN 开关等字段已被 Nikki RS 的 Mixin Config 管理，请勿在此重复声明以免冲突。"
        ],
        example: "global-client-fingerprint: chrome\nexperimental:\n  ignore-resolve-fail: true"
    }
];

function renderModuleDoc(item) {
    const box = E('div', { 'class': 'cbi-section', 'style': 'background:var(--background-color-high,#f6f8fa);border:1px solid var(--border-color,#d0d7de);border-radius:6px;padding:.8em 1em;margin:.5em 0' });
    box.appendChild(E('h3', { 'style': 'margin-top:0' }, item.label + ' — ' + _('说明与示例')));
    (item.paras || []).forEach(function (text) {
        box.appendChild(E('p', { 'style': 'margin:.35em 0;line-height:1.55' }, text));
    });
    if (item.example) {
        box.appendChild(E('p', { 'style': 'margin:.6em 0 .2em;font-weight:bold' }, _('示例(可直接粘贴到编辑器后按需修改):')));
        box.appendChild(E('pre', {
            'style': 'background:var(--background-color-high,#0d1117);color:var(--foreground-color,#e6edf3);padding:.8em;border-radius:6px;overflow:auto;max-height:22em;font-family:monospace;font-size:12px;line-height:1.5;white-space:pre'
        }, item.example));
    }
    return box;
}

function initialModule() {
    const id = new URLSearchParams(window.location.search).get('module');
    return modules.some(function (module) { return module.id === id; }) ? id : 'general';
}

function notify(message, success) {
    ui.addNotification(null, E('p', {}, message), success ? 'info' : 'danger');
}

function pathFor(module) {
    return '/etc/nikki-rs/overrides/' + module + '.yaml';
}

return view.extend({
    load: function () {
        return nikki.configSnapshot(pathFor(initialModule()));
    },
    render: function (initial) {
        let activeModule = initialModule();
        let savedContent = initial && initial.success ? initial.content : '{}\n';
        let savedRevision = initial && initial.success ? initial.revision : '';
        const heading = E('h2', {}, _('Advanced Clash Config'));
        const introduction = E('p', {},
            _('Manage advanced configuration as separate YAML modules. Original profiles and subscriptions are not modified. Each module overrides the selected profile and LuCI mixin; nikki-rules, nikki-proxies and nikki-proxy-groups prepend entries.'));
        const selector = E('select', { 'class': 'cbi-input-select', 'id': 'override-module' },
            modules.map(function (module) {
                return E('option', { 'value': module.id }, module.label);
            }));
        selector.value = activeModule;
        const hint = E('p', { 'class': 'cbi-value-description' }, modules.find(function (module) { return module.id === activeModule; }).hint);
        const docBox = renderModuleDoc(modules.find(function (module) { return module.id === activeModule; }));
        const editor = E('textarea', {
            'class': 'cbi-input-textarea',
            'rows': 26,
            'wrap': 'off',
            'spellcheck': 'false',
            'style': 'width:100%;min-height:440px;font-family:monospace;resize:vertical'
        }, savedContent);
        const dirtyStatus = E('p', { 'class': 'cbi-value-description' }, _('All changes saved'));
        const status = E('p', { 'class': 'cbi-value-description' },
            _('Saving does not restart the proxy. Preview uses the last generated base profile; restart Nikki RS after saving to apply changes.'));
        const ruleVisual = E('div', { 'class': 'nikki-rules-visual', 'style': 'display:none' });
        const history = E('div', {});
        const controls = E('div', { 'class': 'cbi-page-actions' });
        const busy = function (running) {
            Array.from(controls.querySelectorAll('button')).forEach(function (button) {
                button.disabled = running;
            });
            selector.disabled = running;
            editor.disabled = running;
            history.inert = running;
        };
        let inFlight = false;
        const run = function (action) {
            if (inFlight) return;
            inFlight = true;
            busy(true);
            return Promise.resolve().then(action).catch(function (error) {
                notify(String(error), false);
            }).finally(function () {
                busy(false);
                inFlight = false;
            });
        };
        const renderRulesVisual = function () {
            ruleVisual.replaceChildren();
            ruleVisual.style.display = selector.value === 'rules' ? '' : 'none';
            if (selector.value !== 'rules') return;
            const preview = makeButton(_('Preview routing rules'), 'action', function () {
                return nikki.overridePreview('rules', editor.value).then(function (result) {
                    if (!result.success) throw new Error(result.error || _('Could not produce preview'));
                    const afterView = result.rules;
                    if (!afterView || !Array.isArray(afterView.rules))
                        throw new Error(_('Rule details could not be extracted from the merged profile'));
                    const report = diff.rulesReport({ rules: [], rule_providers: [] }, afterView);
                    ui.showModal(_('Routing rules preview'), [
                        E('p', {}, _('These rules are shown in their effective top-to-bottom order after merging the current base profile and this module.')),
                        report,
                        E('div', { 'class': 'right' }, E('button', {
                            'type': 'button', 'class': 'btn', 'click': ui.hideModal
                        }, _('Close')))
                    ], 'wide');
                });
            });
            ruleVisual.appendChild(preview);
            ruleVisual.appendChild(E('p', { 'class': 'cbi-value-description' },
                _('Preview the effective ordered rules as typed conditions and target policies. The YAML below remains the source of truth.')));
        };
        editor.addEventListener('input', function () {
            dirtyStatus.textContent = editor.value === savedContent ? _('All changes saved') :
                _('Unsaved changes — save or discard before switching modules');
        });
        selector.addEventListener('change', function () {
            const selected = selector.value;
            if (editor.value !== savedContent &&
                !window.confirm(_('Discard unsaved changes in this module?'))) {
                selector.value = activeModule;
                return;
            }
            const item = modules.find(function (module) { return module.id === selected; });
            hint.textContent = item.hint;
            docBox.replaceWith(renderModuleDoc(item));
            run(function () {
                return nikki.configSnapshot(pathFor(selected)).then(function (snapshot) {
                    if (!snapshot.success) throw new Error(snapshot.error || _('Cannot read module'));
                    if (selector.value === selected) {
                        editor.value = snapshot.content;
                        savedContent = snapshot.content;
                        savedRevision = snapshot.revision;
                        activeModule = selected;
                        dirtyStatus.textContent = _('All changes saved');
                        history.replaceChildren();
                        renderRulesVisual();
                    }
                }).catch(function (error) {
                    selector.value = activeModule;
                    throw error;
                });
            });
        });

        const save = function () {
            const content = editor.value;
            const path = pathFor(selector.value);
            if (!savedRevision) throw new Error(_('Reload this module before saving'));
            return nikki.saveConfigRevision(path, content, savedRevision).then(function (result) {
                if (!result.success) throw new Error(result.error || _('Save failed'));
                return nikki.configSnapshot(path).then(function (snapshot) {
                    if (!snapshot.success) throw new Error(snapshot.error || _('Cannot refresh saved module'));
                    savedContent = snapshot.content;
                    savedRevision = snapshot.revision;
                    dirtyStatus.textContent = _('All changes saved');
                    notify(_('Module saved. Restart Nikki RS after checking the preview to apply it.'), true);
                });
            });
        };
        const makeButton = function (label, style, onclick) {
            return E('button', {
                'class': 'btn cbi-button cbi-button-' + style,
                'type': 'button',
                'click': function () { return run(onclick); }
            }, label);
        };
        controls.appendChild(makeButton(_('Validate YAML'), 'action', function () {
            return nikki.validateConfig(pathFor(selector.value), editor.value).then(function (result) {
                notify(result.success ? _('YAML mapping is valid.') :
                    (result.error || _('Invalid YAML')), result.success);
            });
        }));
        controls.appendChild(makeButton(_('Preview merged configuration'), 'action', function () {
            return nikki.overridePreview(selector.value, editor.value).then(function (result) {
                if (!result.success) {
                    notify(result.error || _('Could not produce preview'), false);
                    return;
                }
                const preview = E('textarea', {
                    'readonly': '',
                    'rows': 26,
                    'wrap': 'off',
                    'spellcheck': 'false',
                    'style': 'width:100%;min-height:450px;font-family:monospace'
                }, result.content);
                ui.showModal(_('Merged configuration preview'), [
                    E('p', {}, _('Read-only preview based on the last generated profile. The router may enforce additional TUN safety options during startup. This output can contain proxy credentials.')),
                    preview,
                    E('div', { 'class': 'right' }, E('button', {
                        'class': 'btn',
                        'click': ui.hideModal
                    }, _('Close')))
                ], 'wide');
            });
        }));
        controls.appendChild(makeButton(_('Test with installed core'), 'action', function () {
            return nikki.overrideTest(selector.value, editor.value).then(function (result) {
                notify(result.success ?
                    _('The installed clash-rs core accepted this candidate configuration.') :
                    (result.error || _('Core preflight failed')), result.success);
            });
        }));
        controls.appendChild(makeButton(_('Diagnose effective config'), 'action', function () {
            return nikki.overrideInspect(selector.value, editor.value).then(function (result) {
                if (!result.success) {
                    notify(result.error || _('Diagnostics unavailable'), false);
                    return;
                }
                const info = JSON.parse(result.info);
                const line = function (label, value) {
                    return E('div', { 'style': 'padding:.25em 0' }, [
                        E('strong', {}, label + ': '), String(value)
                    ]);
                };
                ui.showModal(_('Clash configuration diagnostics'), [
                    E('p', {}, _('Summary of the merged configuration. No proxy credentials or rule contents are shown.')),
                    line(_('Routing mode'), info.mode || _('Not specified')),
                    line(_('DNS enhanced mode'), info.dns_mode || _('Not specified')),
                    line(_('Rules'), info.rules),
                    line(_('Proxies'), info.proxies),
                    line(_('Proxy groups'), info.groups),
                    line(_('Duplicate rules'), info.duplicate_rules),
                    info.duplicate_rules > 0 ? E('p', { 'style': 'font-weight:bold' },
                        _('Duplicate routing rules were detected; consider removing redundant entries.')) : E('p', {}, _('No exact duplicate rules found.')),
                    E('div', { 'class': 'right' }, E('button', {
                        'class': 'btn', 'click': ui.hideModal
                    }, _('Close')))
                ]);
            });
        }));
        controls.appendChild(makeButton(_('Review configuration changes'), 'action', function () {
            return nikki.overrideAnalyze(selector.value, editor.value).then(function (result) {
                if (!result.success || !result.report) {
                    notify(result.error || _('Configuration impact analysis failed'), false);
                    return;
                }
                const report = result.report;
                const changes = Array.isArray(report.changed_sections) ? report.changed_sections : [];
                const before = report.before || {};
                const after = report.after || {};
                const metrics = [
                    [_('Rules'), 'rules'],
                    [_('Proxy nodes'), 'proxies'],
                    [_('Proxy groups'), 'groups'],
                    [_('Rule providers'), 'rule_providers']
                ];
                const rows = metrics.map(function (metric) {
                    return E('tr', {}, [
                        E('td', {}, metric[0]),
                        E('td', {}, String(before[metric[1]] ?? 0)),
                        E('td', {}, String(after[metric[1]] ?? 0))
                    ]);
                });
                const warnings = [];
                if ((after.duplicate_rules || 0) > 0)
                    warnings.push(_('Duplicate rules detected: ') + after.duplicate_rules);
                if ((after.duplicate_proxy_names || 0) > 0)
                    warnings.push(_('Duplicate proxy names detected: ') + after.duplicate_proxy_names);
                if ((after.duplicate_group_names || 0) > 0)
                    warnings.push(_('Duplicate proxy group names detected: ') + after.duplicate_group_names);
                if (!after.dns && !after.dns2)
                    warnings.push(_('Neither DNS nor DNS2 is enabled in the effective profile.'));
                if (after.ebpf && (after.tun || after.tun_listeners > 0))
                    warnings.push(_('eBPF and TUN conflict in the effective profile.'));
                ui.showModal(_('Configuration change review'), [
                    E('p', {}, _('Compared the saved effective profile with the proposed unsaved module change. Values, node credentials and rule text are not included.')),
                    E('p', {}, [
                        E('strong', {}, _('Changed top-level sections: ')),
                        changes.length ? changes.map(function (key, index) {
                            return E('span', {}, [
                                index ? ', ' : '',
                                E('code', {}, String(key))
                            ]);
                        }) : _('None')
                    ]),
                    E('table', { 'class': 'table', 'style': 'width:100%' }, [
                        E('thead', {}, E('tr', {}, [
                            E('th', {}, _('Metric')),
                            E('th', {}, _('Saved')),
                            E('th', {}, _('Proposed'))
                        ])),
                        E('tbody', {}, rows)
                    ]),
                    E('p', {}, [
                        E('strong', {}, _('eBPF: ')),
                        after.ebpf ? _('Enabled') : _('Disabled'),
                        ' · ',
                        E('strong', {}, _('TUN: ')),
                        after.tun ? _('Enabled') : _('Disabled')
                    ]),
                    warnings.length ? E('ul', {}, warnings.map(function (message) {
                        return E('li', {}, message);
                    })) : E('p', {}, _('No basic structural warnings found.')),
                    E('p', { 'class': 'cbi-value-description' },
                        _('This is a static review, not a successful clash-rs core test. Use Test with installed core for runtime validation.')),
                    E('div', { 'class': 'right' }, E('button', {
                        'type': 'button', 'class': 'btn', 'click': ui.hideModal
                    }, _('Close')))
                ], 'wide');
            });
        }));
        controls.appendChild(makeButton(_('Save module'), 'positive', save));
        controls.appendChild(makeButton(_('Save, test and apply safely'), 'positive', function () {
            if (!savedRevision) throw new Error(_('Reload this module before applying'));
            if (!window.confirm(_('This will test the merged Clash configuration, save your changes and restart Nikki RS. Connectivity may be briefly interrupted. If the restart or health check fails, the previous module will be restored. Continue?')))
                return;
            const module = selector.value;
            const path = pathFor(module);
            const content = editor.value;
            return nikki.configApply(module, content, savedRevision).then(function (result) {
                if (!result.success) {
                    if (result.status === 'ROLLED_BACK')
                        throw new Error(_('The new configuration did not start correctly. The previous module was restored and the service was restarted. Your unsaved draft is still in the editor.'));
                    if (result.status === 'ROLLBACK_FAILED')
                        throw new Error(_('Recovery was not confirmed. Check Nikki RS status and the router console immediately before making further changes.'));
                    if (result.status === 'SERVICE_NOT_RUNNING')
                        throw new Error(_('Nikki RS is not running. Start the service first, or use Save module without applying.'));
                    if (result.status === 'PREFLIGHT_FAILED')
                        throw new Error(_('The installed clash-rs core rejected the candidate configuration, or a remote provider failed to initialize. Nothing was saved.'));
                    if (result.status === 'CONFLICT')
                        throw new Error(_('The module changed on disk. Reload it before trying again.'));
                    throw new Error(_('Safe apply did not complete: ') + String(result.status || 'FAILED'));
                }
                return nikki.configSnapshot(path).then(function (snapshot) {
                    if (!snapshot.success) throw new Error(_('Applied, but could not refresh the editor revision.'));
                    savedContent = snapshot.content;
                    savedRevision = snapshot.revision;
                    editor.value = snapshot.content;
                    dirtyStatus.textContent = _('All changes saved');
                    notify(_('Configuration applied and the restarted Nikki RS service passed its health check.'), true);
                });
            });
        }));

        controls.appendChild(makeButton(_('Revision history'), 'action', function () {
            const path = pathFor(selector.value);
            return nikki.listConfigBackups(path).then(function (result) {
                const revisions = result.backups || [];
                history.replaceChildren();
                if (!revisions.length) {
                    history.appendChild(E('p', {}, _('No saved revisions available.')));
                    return;
                }
                history.appendChild(E('h3', {}, _('Recent versions')));
                revisions.forEach(function (backup) {
                    history.appendChild(E('div', { 'style': 'margin:.4em 0' }, [
                        E('code', { 'style': 'margin-right:1em' }, backup),
                        E('button', {
                            'type': 'button', 'class': 'btn cbi-button',
                            'click': function () {
                                if (!window.confirm(_('Restore this revision? The current version will be backed up.'))) return;
                                run(function () {
                                    return nikki.restoreConfig(path, backup).then(function (result) {
                                        if (!result.success) throw new Error(_('Could not restore revision'));
                                        return nikki.configSnapshot(path).then(function (snapshot) {
                                            if (!snapshot.success) throw new Error(_('Cannot reload restored module'));
                                            if (path === pathFor(selector.value)) {
                                                editor.value = snapshot.content;
                                                savedContent = snapshot.content;
                                                savedRevision = snapshot.revision;
                                                dirtyStatus.textContent = _('All changes saved');
                                            }
                                            notify(_('Revision restored. Restart to apply.'), true);
                                        });
                                    });
                                });
                            }
                        }, _('Restore'))
                    ]));
                });
            });
        }));

        renderRulesVisual();
        return E('div', { 'class': 'cbi-map' }, [
            heading, introduction,
            E('div', { 'class': 'cbi-section' }, [
                E('h3', {}, _('Configuration module')),
                E('div', { 'class': 'cbi-value' }, [
                    E('label', { 'class': 'cbi-value-title', 'for': 'override-module' }, _('Module')),
                    E('div', { 'class': 'cbi-value-field' }, [selector, hint]),
                    docBox
                ]),
                E('p', { 'class': 'cbi-value-description' }, [
                    _('For routing rules and rule providers, use '),
                    E('a', { 'href': L.url('admin/services/nikki-rs/mixin') }, _('Mixin Config')),
                    _('. Previously saved YAML overrides remain editable here.')
                ]),
                dirtyStatus, ruleVisual, editor, status, history
            ]),
            controls
        ]);
    },
    handleSave: null,
    handleSaveApply: null,
    handleReset: null
});
