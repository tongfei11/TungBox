'use strict';
'require view';
'require ui';
'require view.tungbox.api as api';

return view.extend({
	load: function() {
		return api.getConfig();
	},

	render: function(cfgWrap) {
		const activeCfg = (cfgWrap && cfgWrap.active) || {};
		const rules = activeCfg.custom_rules || [];

		const typeSelect = E('select', { class: 'cbi-input-select' }, [
			E('option', { value: 'domain_suffix' }, '域名后缀 (domain_suffix)'),
			E('option', { value: 'domain' }, '完整域名 (domain)'),
			E('option', { value: 'domain_keyword' }, '域名关键字 (domain_keyword)'),
			E('option', { value: 'ip_cidr' }, '目标 IP CIDR (ip_cidr)'),
			E('option', { value: 'source_ip_cidr' }, '源设备/网段 CIDR (source_ip_cidr)'),
			E('option', { value: 'rule_set' }, '规则集 (rule_set)')
		]);
		const valInput = E('input', { type: 'text', class: 'cbi-input-text', placeholder: '例如 google.com 或 192.168.1.50/32' });
		const outSelect = E('select', { class: 'cbi-input-select' }, [
			E('option', { value: 'proxy' }, '代理 (proxy)'),
			E('option', { value: 'direct' }, '直连 (direct)')
		]);

		const saveRules = function(nextRules) {
			const next = JSON.parse(JSON.stringify(activeCfg));
			next.custom_rules = nextRules;
			return api.applyConfig(cfgWrap.revision || 1, next)
				.then(() => window.location.reload())
				.catch((err) => ui.addNotification(null, E('p', err.message), 'error'));
		};

		return E('div', { class: 'cbi-map' }, [
			E('h2', {}, '规则与规则集'),
			E('p', { class: 'cbi-section-descr' }, '路由器无法识别远端终端的进程名与进程路径；从桌面端迁移的 process_name/process_path 规则会被自动跳过，建议改为设备策略或源网段规则。'),

			E('div', { class: 'cbi-section' }, [
				E('h3', {}, '自定义规则'),
				E('div', { class: 'table' }, rules.length ? rules.map(function(r, idx) {
					const unsupported = r.match_type === 'process_name' || r.match_type === 'process_path';
					return E('div', { class: 'tr' }, [
						E('div', { class: 'td left' }, r.match_type + (unsupported ? ' [路由器不支持，已跳过]' : '')),
						E('div', { class: 'td left' }, r.value),
						E('div', { class: 'td left' }, r.outbound),
						E('div', { class: 'td right' }, [
							E('button', {
								class: 'btn cbi-button-remove',
								click: ui.createHandlerFn(this, function() {
									const copy = rules.slice();
									copy.splice(idx, 1);
									return saveRules(copy);
								})
							}, '删除')
						])
					]);
				}) : [E('div', { class: 'tr' }, [E('div', { class: 'td left' }, '暂无自定义规则')])])
			]),

			E('div', { class: 'cbi-section' }, [
				E('h3', {}, '添加规则'),
				E('div', { class: 'cbi-value' }, [E('label', { class: 'cbi-value-title' }, '匹配类型'), E('div', { class: 'cbi-value-field' }, typeSelect)]),
				E('div', { class: 'cbi-value' }, [E('label', { class: 'cbi-value-title' }, '匹配值'), E('div', { class: 'cbi-value-field' }, valInput)]),
				E('div', { class: 'cbi-value' }, [E('label', { class: 'cbi-value-title' }, '目标出站'), E('div', { class: 'cbi-value-field' }, outSelect)]),
				E('div', { class: 'right' }, [
					E('button', {
						class: 'btn cbi-button-action',
						click: ui.createHandlerFn(this, function() {
							if (!valInput.value.trim()) return;
							const copy = rules.slice();
							copy.push({
								id: 'rule-' + Date.now(),
								match_type: typeSelect.value,
								value: valInput.value.trim(),
								outbound: outSelect.value,
								enabled: true
							});
							return saveRules(copy);
						})
					}, '添加并应用')
				])
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
