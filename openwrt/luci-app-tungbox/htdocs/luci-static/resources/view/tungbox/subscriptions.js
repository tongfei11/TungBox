'use strict';
'require view';
'require ui';
'require view.tungbox.api as api';

return view.extend({
	load: function() {
		return Promise.all([api.listSubscriptions(), api.getConfig()]);
	},

	render: function(results) {
		const subData = results[0] || {};
		const cfgWrap = results[1] || {};
		const activeCfg = cfgWrap.active || {};
		const items = subData.items || [];
		const activeId = subData.active_subscription || '';

		const nameInput = E('input', { type: 'text', class: 'cbi-input-text', placeholder: '订阅名称' });
		const urlInput = E('input', { type: 'text', class: 'cbi-input-text', placeholder: '订阅 URL（可选，拉取默认优先走代理、不通回退直连）' });
		const textInput = E('textarea', { class: 'cbi-input-textarea', rows: 5, placeholder: '或直接粘贴 sing-box JSON / Base64 / Clash YAML' });
		const previewBox = E('div', { class: 'cbi-section-descr' }, '');

		const detailBox = E('div', { class: 'cbi-section-descr' }, '点选列表中的订阅可在此查看详情；点击「切换订阅」才提交生效。');

		return E('div', { class: 'cbi-map' }, [
			E('h2', {}, '订阅管理'),
			E('p', {}, '当前生效订阅：' + (activeId || '无')),

			E('div', { class: 'cbi-section' }, [
				E('h3', {}, '已保存订阅'),
				E('div', { class: 'table' }, items.length ? items.map(function(sub) {
					const isCurrent = sub.id === activeId;
					return E('div', { class: 'tr' }, [
						E('div', {
							class: 'td left',
							style: 'cursor:pointer',
							click: function() {
								detailBox.textContent = '查看详情：' + sub.name + ' (' + sub.id + ') · 节点数 ' + sub.node_count + ' · 来源 ' + (sub.source_url || sub.source_type);
							}
						}, isCurrent ? E('strong', {}, sub.name + ' [当前生效]') : sub.name),
						E('div', { class: 'td left' }, sub.node_count + ' 节点'),
						E('div', { class: 'td right' }, [
							E('button', {
								class: 'btn cbi-button-apply',
								disabled: isCurrent,
								click: ui.createHandlerFn(this, function() {
									const next = JSON.parse(JSON.stringify(activeCfg));
									next.active_subscription = sub.id;
									return api.applyConfig(cfgWrap.revision || 1, next)
										.then(function(task) {
											if (task.status === 'awaiting_confirm') {
												api.showConfirmModal(task, () => window.location.reload());
											} else {
												window.location.reload();
											}
										})
										.catch((err) => ui.addNotification(null, E('p', err.message), 'error'));
								})
							}, isCurrent ? '生效中' : '切换订阅')
						])
					]);
				}) : [E('div', { class: 'tr' }, [E('div', { class: 'td left' }, '暂无订阅')])]),
				detailBox
			]),

			E('div', { class: 'cbi-section' }, [
				E('h3', {}, '导入新订阅（先校验预览，再保存）'),
				E('div', { class: 'cbi-value' }, [E('label', { class: 'cbi-value-title' }, '名称'), E('div', { class: 'cbi-value-field' }, nameInput)]),
				E('div', { class: 'cbi-value' }, [E('label', { class: 'cbi-value-title' }, '订阅 URL'), E('div', { class: 'cbi-value-field' }, urlInput)]),
				E('div', { class: 'cbi-value' }, [E('label', { class: 'cbi-value-title' }, '粘贴内容'), E('div', { class: 'cbi-value-field' }, textInput)]),
				previewBox,
				E('div', { class: 'right' }, [
					E('button', {
						class: 'btn cbi-button-neutral',
						click: ui.createHandlerFn(this, function() {
							return api.previewSubscription(textInput.value, urlInput.value)
								.then(function(p) {
									previewBox.textContent = '校验通过：格式 ' + p.format + '，可用节点 ' + p.node_count + ' 个，跳过 ' + (p.skipped ? p.skipped.length : 0) + ' 项。';
								})
								.catch((err) => { previewBox.textContent = '校验失败：' + err.message; });
						})
					}, '校验并预览'),
					' ',
					E('button', {
						class: 'btn cbi-button-action',
						click: ui.createHandlerFn(this, function() {
							const srcType = textInput.value.trim() ? 'text' : 'url';
							return api.importSubscription(nameInput.value || '未命名订阅', srcType, textInput.value, urlInput.value)
								.then(() => window.location.reload())
								.catch((err) => ui.addNotification(null, E('p', err.message), 'error'));
						})
					}, '保存订阅')
				])
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
