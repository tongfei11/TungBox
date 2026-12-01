'use strict';
'require view';
'require ui';
'require view.tungbox.api as api';

return view.extend({
	load: function() {
		return Promise.all([api.status(), api.listProxies().catch(() => ({ proxies: {} }))]);
	},

	render: function(results) {
		const st = results[0] || {};
		const proxies = (results[1] && results[1].proxies) || {};
		const groups = Object.keys(proxies).filter(function(k) {
			const p = proxies[k];
			return p && Array.isArray(p.all) && p.all.length > 0;
		});

		const sections = groups.map(function(groupName) {
			const g = proxies[groupName];
			return E('div', { class: 'cbi-section' }, [
				E('h3', {}, groupName + ' (当前: ' + (g.now || '-') + ')'),
				E('div', { class: 'table' }, g.all.map(function(nodeName) {
					const isActive = g.now === nodeName;
					return E('div', { class: 'tr' }, [
						E('div', { class: 'td left' }, isActive ? E('strong', {}, nodeName + ' [当前]') : nodeName),
						E('div', { class: 'td right' }, [
							E('button', {
								class: 'btn ' + (isActive ? 'cbi-button-neutral' : 'cbi-button-action'),
								disabled: isActive,
								click: ui.createHandlerFn(this, function() {
									return api.selectNode(groupName, nodeName)
										.then(() => window.location.reload())
										.catch((err) => ui.addNotification(null, E('p', err.message), 'error'));
								})
							}, isActive ? '已选中' : '切换')
						])
					]);
				}))
			]);
		});

		return E('div', { class: 'cbi-map' }, [
			E('h2', {}, '节点与策略组'),
			!st.enabled
				? E('div', { class: 'alert-message warning' }, '透明代理未开启，请先在「概览」启动服务后查看和切换节点。')
				: (sections.length ? sections : E('p', {}, '暂无可用代理分组，请先导入并切换订阅。'))
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
