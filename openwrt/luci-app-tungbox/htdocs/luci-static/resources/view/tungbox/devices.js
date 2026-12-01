'use strict';
'require view';
'require ui';
'require view.tungbox.api as api';

return view.extend({
	load: function() {
		return Promise.all([api.getConfig(), api.hostHints()]);
	},

	render: function(results) {
		const cfgWrap = results[0] || {};
		const activeCfg = cfgWrap.active || {};
		const hints = results[1] || {};

		const byMac = {};
		(activeCfg.devices || []).forEach(function(d) {
			byMac[d.mac.toLowerCase()] = Object.assign({}, d);
		});
		Object.keys(hints).forEach(function(macRaw) {
			const mac = macRaw.toLowerCase();
			const info = hints[macRaw] || {};
			if (!byMac[mac]) {
				byMac[mac] = {
					mac: mac,
					name: info.name || mac,
					ipv4: (info.ipaddrs && info.ipaddrs[0]) || null,
					ipv6: (info.ip6addrs && info.ip6addrs[0]) || null,
					policy: activeCfg.default_device_policy || 'bypass',
					outbound_group: null
				};
			} else {
				if (!byMac[mac].name && info.name) byMac[mac].name = info.name;
				if (info.ipaddrs && info.ipaddrs[0]) byMac[mac].ipv4 = info.ipaddrs[0];
				if (info.ip6addrs && info.ip6addrs[0]) byMac[mac].ipv6 = info.ip6addrs[0];
			}
		});

		const deviceList = Object.keys(byMac).sort().map((m) => byMac[m]);
		const defaultPolicySelect = E('select', { class: 'cbi-input-select' }, [
			E('option', { value: 'bypass', selected: activeCfg.default_device_policy === 'bypass' }, '默认不走代理（白名单：仅接管指定设备）'),
			E('option', { value: 'rule', selected: activeCfg.default_device_policy === 'rule' }, '默认按规则分流（全网接管，可单独排除设备）')
		]);

		const policySelects = {};
		const rows = deviceList.map(function(dev) {
			const sel = E('select', { class: 'cbi-input-select' }, [
				E('option', { value: 'rule', selected: dev.policy === 'rule' }, '按规则分流'),
				E('option', { value: 'force_proxy', selected: dev.policy === 'force_proxy' }, '强制代理'),
				E('option', { value: 'bypass', selected: dev.policy === 'bypass' }, '不走代理'),
				E('option', { value: 'block', selected: dev.policy === 'block' }, '屏蔽外网')
			]);
			policySelects[dev.mac] = sel;
			return E('div', { class: 'tr' }, [
				E('div', { class: 'td left' }, dev.name || dev.mac),
				E('div', { class: 'td left' }, dev.mac),
				E('div', { class: 'td left' }, [dev.ipv4 || '-', dev.ipv6 ? ' / ' + dev.ipv6 : ''].join('')),
				E('div', { class: 'td left' }, sel)
			]);
		});

		const addMac = E('input', { type: 'text', class: 'cbi-input-text', placeholder: 'aa:bb:cc:dd:ee:ff' });
		const addName = E('input', { type: 'text', class: 'cbi-input-text', placeholder: '设备备注' });
		const addPolicy = E('select', { class: 'cbi-input-select' }, [
			E('option', { value: 'rule' }, '按规则分流'),
			E('option', { value: 'force_proxy' }, '强制代理'),
			E('option', { value: 'bypass' }, '不走代理'),
			E('option', { value: 'block' }, '屏蔽外网')
		]);

		const submitDevices = function(extraDevice) {
			const next = JSON.parse(JSON.stringify(activeCfg));
			next.default_device_policy = defaultPolicySelect.value;
			next.devices = deviceList.map(function(d) {
				return Object.assign({}, d, { policy: policySelects[d.mac].value });
			});
			if (extraDevice) {
				next.devices.push(extraDevice);
			}
			return api.applyConfig(cfgWrap.revision || 1, next)
				.then(function(task) {
					if (task.status === 'awaiting_confirm') {
						api.showConfirmModal(task, () => window.location.reload());
					} else {
						window.location.reload();
					}
				})
				.catch((err) => ui.addNotification(null, E('p', err.message), 'error'));
		};

		return E('div', { class: 'cbi-map' }, [
			E('h2', {}, '设备管理'),
			E('p', { class: 'cbi-section-descr' }, '按 MAC 识别局域网设备并分别控制策略：按规则分流、强制代理、不走代理（不吃 Fake-IP）或屏蔽外网。提示：手机/电脑开启「随机 MAC / 私有无线局域网地址」会导致策略失效，建议对需要固定策略的设备关闭该 Wi-Fi 的随机 MAC。'),

			E('div', { class: 'cbi-section' }, [
				E('h3', {}, '默认接管策略'),
				E('div', { class: 'cbi-value' }, [
					E('label', { class: 'cbi-value-title' }, '未单独配置设备的默认策略'),
					E('div', { class: 'cbi-value-field' }, defaultPolicySelect)
				])
			]),

			E('div', { class: 'cbi-section' }, [
				E('h3', {}, '已发现与已配置设备'),
				E('div', { class: 'table' }, [
					E('div', { class: 'tr table-titles' }, [
						E('div', { class: 'th left' }, '设备名'),
						E('div', { class: 'th left' }, 'MAC'),
						E('div', { class: 'th left' }, 'IPv4 / IPv6'),
						E('div', { class: 'th left' }, '策略')
					])
				].concat(rows.length ? rows : [E('div', { class: 'tr' }, [E('div', { class: 'td left' }, '暂未发现设备，可在下方手动添加 MAC')])])),
				E('div', { class: 'right' }, [
					E('button', {
						class: 'btn cbi-button-apply',
						click: ui.createHandlerFn(this, () => submitDevices(null))
					}, '保存并应用设备策略')
				])
			]),

			E('div', { class: 'cbi-section' }, [
				E('h3', {}, '手动添加设备'),
				E('div', { class: 'cbi-value' }, [E('label', { class: 'cbi-value-title' }, 'MAC 地址'), E('div', { class: 'cbi-value-field' }, addMac)]),
				E('div', { class: 'cbi-value' }, [E('label', { class: 'cbi-value-title' }, '备注名'), E('div', { class: 'cbi-value-field' }, addName)]),
				E('div', { class: 'cbi-value' }, [E('label', { class: 'cbi-value-title' }, '策略'), E('div', { class: 'cbi-value-field' }, addPolicy)]),
				E('div', { class: 'right' }, [
					E('button', {
						class: 'btn cbi-button-action',
						click: ui.createHandlerFn(this, function() {
							if (!addMac.value.trim()) return;
							return submitDevices({
								mac: addMac.value.trim(),
								name: addName.value.trim() || addMac.value.trim(),
								ipv4: null,
								ipv6: null,
								policy: addPolicy.value,
								outbound_group: null
							});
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
