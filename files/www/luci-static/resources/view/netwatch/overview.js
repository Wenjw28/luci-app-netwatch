/* SPDX-License-Identifier: GPL-2.0-only */
'use strict';

'require view';
'require form';
'require fs';
'require poll';

function stateName(state) {
	switch (state) {
	case 'disabled': return _('已禁用');
	case 'boot_wait': return _('开机等待中');
	case 'online': return _('在线');
	case 'offline': return _('离线');
	case 'cooldown': return _('重启冷却中');
	case 'restarting': return _('正在重启');
	case 'restarted': return _('重启完成');
	default: return state || '-';
	}
}

function fmtTime(ts) {
	if (!ts)
		return _('从未');
	return new Date(ts * 1000).toLocaleString();
}

function fmtDuration(sec) {
	sec = Number(sec) || 0;
	if (sec < 60)
		return _('%d 秒').format(sec);
	var m = Math.floor(sec / 60), s = sec % 60;
	if (m < 60)
		return _('%d 分 %d 秒').format(m, s);
	var h = Math.floor(m / 60);
	m = m % 60;
	return _('%d 小时 %d 分').format(h, m);
}

return view.extend({
	load: function() {
		return fs.read('/tmp/netwatch/status.json').then(function(data) {
			return JSON.parse(data);
		}).catch(function() {
			return null;
		});
	},

	renderStatus: function(st) {
		if (!st)
			return E('p', {}, _('暂无状态数据，服务可能尚未启动。'));

		var rows = [
			[_('运行状态'), stateName(st.state)],
			[_('联网状态'), st.online ? _('在线') : _('离线')],
			[_('当前已断网'), fmtDuration(st.offline_for)],
			[_('最近检测'), fmtTime(st.last_check)],
			[_('最近重启'), fmtTime(st.last_restart)],
			[_('重启次数'), String(st.restarts || 0)],
			[_('最近动作'), st.last_action || _('无')]
		];

		return E('table', { 'class': 'table' }, rows.map(function(r) {
			return E('tr', {}, [
				E('th', { 'style': 'text-align:left;width:40%' }, r[0]),
				E('td', {}, r[1])
			]);
		}));
	},

	updateStatus: function(st) {
		var el = document.getElementById('netwatch-status');
		if (!el)
			return;
		while (el.firstChild)
			el.removeChild(el.firstChild);
		el.appendChild(this.renderStatus(st));
	},

	refreshStatus: function() {
		var self = this;
		return fs.read('/tmp/netwatch/status.json').then(function(data) {
			return JSON.parse(data);
		}).then(function(st) {
			self.updateStatus(st);
			return st;
		}).catch(function() {
			self.updateStatus(null);
		});
	},

	handleRestart: function() {
		if (!confirm(_('确定立即重启 WAN/PON 吗？网络会中断约几十秒。')))
			return;

		var self = this;
		return fs.exec('/usr/libexec/netwatch/ctl', ['restart']).then(function(res) {
			ui.addNotification(null, E('p', {}, _('已触发重启：%s').format((res.stdout || '').trim() || _('完成'))), 'info');
			return self.refreshStatus();
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, _('重启失败：%s').format(err.message)), 'danger');
		});
	},

	render: function(status) {
		var self = this;
		var m, s, o;

		m = new form.Map('netwatch', _('断网自动重启'),
			_('持续检测互联网连通性，断网达到设定时间后自动重启 WAN 和/或 PON 线路。'));

		s = m.section(form.NamedSection, 'settings', 'netwatch', _('检测设置'));
		s.addremove = false;
		s.anonymous = true;

		o = s.option(form.Flag, 'enabled', _('启用'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'fail_timeout', _('断网持续多少秒后重启'),
			_('例如 120 = 断网满 2 分钟后触发重启。'));
		o.datatype = 'range(10,86400)';
		o.default = '120';

		o = s.option(form.Value, 'check_interval', _('检测间隔（秒）'));
		o.datatype = 'range(5,3600)';
		o.default = '15';

		o = s.option(form.Value, 'boot_delay', _('开机后等待（秒）'),
			_('开机后先等待这段时间再开始检测，避免启动阶段误触发。'));
		o.datatype = 'range(0,600)';
		o.default = '90';

		o = s.option(form.Value, 'cooldown', _('重启后冷却（秒）'),
			_('触发一次重启后，至少等待这么久才会再次触发。'));
		o.datatype = 'range(30,86400)';
		o.default = '300';

		o = s.option(form.Value, 'ping_targets', _('Ping 检测目标'),
			_('空格分隔的 IP 或域名，任意一个 ping 通即认为在线。'));
		o.default = '223.5.5.5 119.29.29.29 114.114.114.114';
		o.rmempty = false;

		o = s.option(form.Value, 'check_url', _('HTTP 备用检测地址'),
			_('可选。Ping 全部失败时用 curl 访问该地址，访问成功也认为在线；留空可关闭。'));
		o.default = 'http://connect.rom.miui.com/generate_204';
		o.rmempty = true;

		s = m.section(form.NamedSection, 'settings', 'netwatch', _('重启动作'));
		s.addremove = false;
		s.anonymous = true;

		o = s.option(form.Flag, 'restart_wan', _('重启 WAN'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'wan_iface', _('WAN 接口名'));
		o.default = 'wan';
		o.depends('restart_wan', '1');

		o = s.option(form.Flag, 'restart_pon', _('重启 PON'),
			_('同时启用时，先重启 PON 并等待，再重启 WAN。'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'pon_wait', _('重启 PON 后等待（秒）'));
		o.datatype = 'range(0,300)';
		o.default = '20';
		o.depends('restart_pon', '1');

		s = m.section(form.NamedSection, 'settings', 'netwatch', _('手动操作'));
		s.addremove = false;
		s.anonymous = true;

		o = s.option(form.Button, '_restartnow', _('立即执行一次重启'));
		o.inputtitle = _('立即重启 WAN/PON');
		o.inputstyle = 'negative';
		o.onclick = this.handleRestart.bind(this);

		var statusBox = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('当前状态')),
			E('div', { 'id': 'netwatch-status' }, this.renderStatus(status))
		]);

		return m.render().then(function(map) {
			poll.add(function() {
				return self.refreshStatus();
			}, 5);
			return E([map, statusBox]);
		});
	}
});
