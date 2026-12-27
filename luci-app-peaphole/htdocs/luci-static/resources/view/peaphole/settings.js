'use strict';
'require view';
'require form';
'require rpc';
'require ui';

const callGetSettings = rpc.declare({ object: 'luci.peaphole', method: 'get_settings', reject: true });
const callSetSettings = rpc.declare({
	object: 'luci.peaphole', method: 'set_settings', params: [ 'settings' ], reject: true
});

const TEXTS = [ 'ssid', 'listen_addr', 'cert', 'key', 'ca' ];
const NUMBERS = [ 'listen_port', 'acct_port', 'default_days', 'max_days', 'session_hours', 'retention_days' ];

// The same rule as is_secret() in the backend. Not a regular expression, as that would confuse the
// scanner for translations
function isSecret(value) {
	return value.length >= 16 && value.length <= 64 &&
		[ ...value ].every(c => c > ' ' && c <= '~' && ![ '"', '\'', '\\', '`', '$' ].includes(c));
}

function errorText(result) {
	switch (result.error) {
	case 'invalid_settings':
		return _('The settings were not saved: %s').format(result.message);
	case 'cert_invalid':
		return _('The settings were not saved. There is a problem with the server certificate: %s').format(result.message);
	case 'check_failed':
		return _('The settings were not saved. FreeRADIUS does not accept the configuration: %s').format(result.message);
	case 'start_failed':
		return _('The settings were not saved. The guest server did not start: %s').format(result.message);
	case 'save_failed':
		return _('The router could not save the settings.');
	default:
		return _('Unexpected error: %s').format(result.message ?? result.error);
	}
}

return view.extend({
	handleSaveApply: null,

	load() {
		return callGetSettings();
	},

	render(result) {
		const { aps, ...main } = result.settings;
		let added = 0;
		let s, o;

		main.enabled = main.enabled ? '1' : '0';

		const map = new form.JSONMap({
			main,
			aps: aps.map(ap => ({ '.name': ap.id, address: ap.address, has_secret: ap.has_secret }))
		}, _('PEAPhole settings'), _('A guest server of its own checks the logins to the guest Wi-Fi. It does not change other RADIUS settings on this router.'));

		map.readonly = !L.hasViewPermission();

		s = map.section(form.NamedSection, 'main', 'main', _('Guest server'));

		o = s.option(form.Flag, 'enabled', _('Switched on'), _('Needs all settings on this page.'));
		o.rmempty = false;

		o = s.option(form.Value, 'ssid', _('Network name (SSID)'),
			_('Only shown on the card. The Wi-Fi network itself is set up in the access points.'));
		o.datatype = 'maxlength(32)';

		o = s.option(form.Value, 'listen_addr', _('Listen address'),
			_('The address of this router that the access points use. The firewall must allow them to reach it.'));
		o.datatype = 'ipaddr("nomask")';

		o = s.option(form.Value, 'listen_port', _('Listen port'), _('UDP. Another RADIUS server often uses 1812.'));
		o.datatype = 'port';
		o.rmempty = false;

		o = s.option(form.Value, 'acct_port', _('Accounting port'),
			_('UDP. Access points report here who is connected.'));
		o.datatype = 'port';
		o.rmempty = false;

		s = map.section(form.TableSection, 'aps', _('Access points'), [
			_('Set the same address, port and shared secret in the settings of the access point, under "WPA Enterprise" and "RADIUS".'),
			' ',
			_('To see who is online, also set the accounting server there: the same address and shared secret, and the accounting port.')
		].join(''));
		s.anonymous = true;
		s.addremove = true;
		s.addbtntitle = _('Add access point');
		// JSONMap counts the sections to name a new one, which can be a name in use after a removal
		s.handleAdd = function(ev) {
			return form.TableSection.prototype.handleAdd.call(this, ev, 'new' + (++added));
		};

		o = s.option(form.Value, 'address', _('Address or subnet'));
		o.datatype = 'ipaddr';
		o.placeholder = '192.0.2.10';
		o.rmempty = false;

		o = s.option(form.Value, 'secret', _('Shared secret'));
		o.password = true;
		o.renderWidget = function(section_id, option_index, cfgvalue) {
			this.placeholder = map.data.get('json', section_id, 'has_secret') == 'true'
				? _('Set, not shown') : _('16 to 64 characters');

			return form.Value.prototype.renderWidget.call(this, section_id, option_index, cfgvalue);
		};
		o.validate = function(section_id, value) {
			if (!value && map.data.get('json', section_id, 'has_secret') == 'true')
				return true;

			return isSecret(value) ||
				_('16 to 64 characters, without spaces, quotes, backslash, backtick and $');
		};

		s = map.section(form.NamedSection, 'main', 'main', _('Server certificate'),
			_('Paths of files in PEM format on this router, for example in /etc/peaphole/.'));

		o = s.option(form.Value, 'cert', _('Certificate'), _('With intermediate certificates, if there are any.'));
		o.placeholder = '/etc/peaphole/server.pem';
		o = s.option(form.Value, 'key', _('Private key'), _('Without a passphrase.'));
		o.placeholder = '/etc/peaphole/server.key';
		o = s.option(form.Value, 'ca', _('CA certificate'));
		o.placeholder = '/etc/peaphole/ca.pem';

		s = map.section(form.NamedSection, 'main', 'main', _('Guest accounts'));

		o = s.option(form.Value, 'default_days', _('Default validity (days)'));
		o.datatype = 'range(1,365)';
		o.rmempty = false;
		o = s.option(form.Value, 'max_days', _('Maximum validity (days)'));
		o.datatype = 'range(1,365)';
		o.rmempty = false;
		o = s.option(form.Value, 'session_hours', _('Session length (hours)'),
			_('After this time, a device must log in again. It does this by itself. A removed guest can stay online this long.'));
		o.datatype = 'range(1,24)';
		o.rmempty = false;
		o = s.option(form.Value, 'retention_days', _('Delete expired guests after (days)'));
		o.datatype = 'range(0,365)';
		o.rmempty = false;

		this.map = map;

		return map.render();
	},

	handleSave() {
		return this.map.save(null, true).then(() => {
			const get = name => this.map.data.get('json', 'main', name) ?? '';
			const settings = { enabled: get('enabled') == '1' };

			TEXTS.forEach(name => { settings[name] = get(name).trim(); });
			NUMBERS.forEach(name => { settings[name] = Number(get(name)); });
			settings.aps = this.map.data.sections('json', 'aps').map(ap => ({
				id: ap['.name'], address: ap.address ?? '', secret: ap.secret ?? ''
			}));

			return callSetSettings(settings);
		}).then(result => {
			if (result.error) {
				ui.addNotification(null, E('p', {}, [ errorText(result) ]), 'error');
				window.scrollTo(0, 0);

				return;
			}

			window.location.reload();
		}).catch(e => {
			// Without a message, the form has marked the fields that are not valid
			if (e?.message)
				ui.addNotification(null, E('p', {}, [ e.message ]), 'error');
		});
	}
});
