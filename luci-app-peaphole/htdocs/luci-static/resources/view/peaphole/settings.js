'use strict';
'require view';
'require form';
'require rpc';
'require ui';
'require peaphole.common as common';

const callGetSettings = rpc.declare({ object: 'luci.peaphole', method: 'get_settings', reject: true });
const callGetSecret = rpc.declare({ object: 'luci.peaphole', method: 'get_secret', reject: true });
const callSetSettings = rpc.declare({
	object: 'luci.peaphole', method: 'set_settings', params: [ 'settings' ], reject: true
});

const INSTRUCTIONS = 'https://github.com/tinkivity/PEAPhole#readme';

const TEXTS = [ 'listen_addr', 'secret', 'router_name', 'cert', 'key', 'ca' ];
const NUMBERS = [ 'listen_port', 'acct_port', 'disconnect_port', 'default_days', 'max_days', 'session_hours', 'retention_days' ];

// The same rule as is_secret() in the backend. Not a regular expression, as that would confuse the
// scanner for translations
function isSecret(value) {
	return value.length >= 16 && value.length <= 64 &&
		[ ...value ].every(c => c > ' ' && c <= '~' && ![ '"', '\'', '\\', '`', '$' ].includes(c));
}

// 24 characters out of 64, which is 144 bits
function makeSecret() {
	const characters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

	return Array.from(crypto.getRandomValues(new Uint8Array(24)), byte => characters[byte % 64]).join('');
}

function labelOf(field) {
	switch (field) {
	case 'listen_addr':
		return _('Listen address');
	case 'secret':
		return _('Shared secret');
	case 'aps':
		return _('Access points');
	case 'cert':
		return _('Certificate');
	case 'key':
		return _('Private key');
	case 'ca':
		return _('CA certificate');
	default:
		return field;
	}
}

// What the form does not check itself. The message of the router is only in English
function reasonOf({ reason, field, fields, message }) {
	switch (reason) {
	case 'missing':
		return _('To switch on the guest server, also fill in: %s').format(fields.map(name => (name == 'aps')
			? _('Access points (tick "This router is an access point", or add another one)') : labelOf(name)).join(', '));
	case 'any_address':
		return _('%s: this address stands for all addresses. Enter a single one.').format(labelOf(field));
	case 'same_port':
		return _('The listen port and the accounting port must differ.');
	case 'default_days':
		return _('The default validity must not be longer than the maximum validity.');
	case 'is_router':
		return _('The list "Other access points" contains this router. Delete it there. The tick at "This router is an access point" is enough.');
	case 'duplicate':
		return _('Two access points have the same address.');
	case 'unreadable':
		return _('%s: there is no file with this path, or it cannot be read.').format(labelOf(field));
	case 'not_pem':
		return _('%s: the file has no certificate in PEM format.').format(labelOf(field));
	case 'expired':
		return _('The server certificate is expired or not valid yet, according to the clock of the router.');
	case 'wrong_ca':
		return _('The server certificate was not issued by this CA for a server.');
	default:
		return message;
	}
}

function errorText(result) {
	switch (result.error) {
	case 'invalid_settings':
	case 'cert_invalid':
		return _('The settings were not saved: %s').format(reasonOf(result));
	case 'check_failed':
		return _('The settings were not saved. FreeRADIUS does not accept the configuration: %s').format(result.message);
	case 'start_failed':
		return _('The settings were not saved. The guest server did not start: %s').format(result.message);
	case 'save_failed':
		return _('The router could not save the settings.');
	default:
		return common.errorText(result);
	}
}

const checked = promise => common.checked(promise, errorText);

// At the top of the page, where it is visible
function showError(e) {
	ui.addNotification(null, E('p', {}, [ e.message ]), 'error');
	window.scrollTo(0, 0);
}

return view.extend({
	handleSaveApply: null,

	load() {
		return Promise.all([
			checked(callGetSettings()),
			common.loadProblems(),
			// Who cannot change the settings does not see the secret either
			L.hasViewPermission() ? checked(callGetSecret()) : {}
		]);
	},

	render([ result, found, { secret } ]) {
		const { aps, ...main } = result.settings;
		const networks = result.networks;
		const readonly = !L.hasViewPermission();
		let added = 0;
		let s, o;

		for (const name of [ 'enabled', 'router_is_ap' ])
			main[name] = main[name] ? '1' : '0';

		// Two fields for the same setting: a list if this router has the network, otherwise text
		main.ssid_router = main.ssid;
		main.ssid_other = main.ssid;
		main.secret = secret || (readonly ? '' : makeSecret());

		const map = new form.JSONMap({
			main,
			aps: aps.map(ap => ({ '.name': ap.id, name: ap.name, address: ap.address, own_secret: ap.own_secret ? '1' : '0' }))
		}, _('PEAPhole settings'), _('A guest server of its own checks the logins to the guest Wi-Fi. It does not change other RADIUS settings on this router.'));

		map.readonly = readonly;

		s = map.section(form.NamedSection, 'main', 'main', _('Guest server'));

		o = s.option(form.Flag, 'enabled', _('Switched on'),
			_('Needs the listen address, the shared secret, the server certificate and at least one access point, which can be this router.'));
		o.rmempty = false;

		o = s.option(form.Value, 'listen_addr', _('Listen address'),
			_('The address of this router that the access points use. The firewall must allow them to reach it.'));
		o.datatype = 'ipaddr("nomask")';

		o = s.option(form.Value, 'secret', _('Shared secret'),
			secret || readonly
				? _('The password between the access points and this server. Copy it to the settings of the Wi-Fi network. Guests never see it.')
				: _('The password between the access points and this server. This one is new and random. Save it, and copy it to the settings of the Wi-Fi network. Guests never see it.'));
		o.password = true;
		o.placeholder = readonly ? _('Not shown') : _('16 to 64 characters');
		o.validate = (section_id, value) => !value || isSecret(value) ||
			_('16 to 64 characters, without spaces, quotes, backslash, backtick and $');

		o = s.option(form.Button, 'new_secret', ' ',
			_('Afterwards, all access points need the new one, too.'));
		o.inputtitle = _('Generate a new secret');
		o.onclick = () => {
			map.lookupOption('secret', 'main')[0].getUIElement('main').setValue(makeSecret());
		};

		o = s.option(form.Value, 'listen_port', _('Listen port'), _('UDP. Another RADIUS server often uses 1812.'));
		o.datatype = 'port';
		o.rmempty = false;

		o = s.option(form.Value, 'acct_port', _('Accounting port'),
			_('UDP. Access points report here who is connected.'));
		o.datatype = 'port';
		o.rmempty = false;

		o = s.option(form.Value, 'disconnect_port', _('Disconnect port'),
			_('UDP. Other access points are asked here to disconnect a guest who was removed. They must allow it, often under the name "CoA", "DAE" or "RFC 5176". This router needs no setting for it.'));
		o.datatype = 'port';
		o.rmempty = false;

		s = map.section(form.NamedSection, 'main', 'main', _('Server certificate'),
			_('Paths of files in PEM format on this router, for example in /etc/peaphole/.'));

		o = s.option(form.Value, 'cert', _('Certificate'), _('With intermediate certificates, if there are any.'));
		o.placeholder = '/etc/peaphole/server.pem';
		o = s.option(form.Value, 'key', _('Private key'), _('Without a passphrase.'));
		o.placeholder = '/etc/peaphole/server.key';
		o = s.option(form.Value, 'ca', _('CA certificate'));
		o.placeholder = '/etc/peaphole/ca.pem';

		s = map.section(form.NamedSection, 'main', 'main', _('Access points'),
			_('The devices that send out the guest Wi-Fi. This can be this router, other devices, or both. Only they may ask this server whether a login is correct.'));

		o = s.option(form.Flag, 'router_is_ap', _('This router is an access point'),
			_('Tick this if the router sends out the guest Wi-Fi itself. If no other device does, you do not have to add any access point below. PEAPhole does not create the Wi-Fi network: do this under "Network" and "Wireless".'));
		o.rmempty = false;

		o = s.option(form.Value, 'router_name', _('Name of this access point'), _('Optional, for example "Office". Shown in the history of a guest.'));
		o.datatype = 'maxlength(64)';
		o.placeholder = _('This router');
		o.depends('router_is_ap', '1');
		o.retain = true;

		s = map.section(form.TableSection, 'aps', _('Other access points'), [
			_('Only for other devices that send out the guest Wi-Fi. If only this router does, leave the list empty.'),
			' ',
			_('Enter the address of the access point itself, not of a controller. It should be a fixed address.'),
			' ',
			_('In the settings of the access point, choose WPA Enterprise, and enter the listen address and the shared secret for two RADIUS servers: authentication with the listen port, and accounting with the accounting port.')
		].join(''));
		s.anonymous = true;
		s.addremove = true;
		s.addbtntitle = _('Add access point');
		s.renderSectionPlaceholder = () => E('em', {}, [
			_('No other access points. None are needed if only this router sends out the guest Wi-Fi.') ]);
		// JSONMap counts the sections to name a new one, which can be a name in use after a removal
		s.handleAdd = function(ev) {
			// Otherwise, the row would be added, but not shown, if there is an error in another field
			return this.map.parse().then(
				() => form.TableSection.prototype.handleAdd.call(this, ev, 'new' + (++added)), showError);
		};
		s.handleRemove = function(section_id, ev) {
			const row = ev.target.closest('.cbi-section-table-row');

			// With an error in another field, the row is removed, but still shown
			return form.TableSection.prototype.handleRemove.call(this, section_id, ev).catch(() => row.remove());
		};

		o = s.option(form.Value, 'name', _('Name'));
		o.datatype = 'maxlength(64)';
		o.placeholder = _('Office');

		o = s.option(form.Value, 'address', _('Address or subnet'));
		o.datatype = 'ipaddr';
		o.placeholder = '192.0.2.10';
		o.rmempty = false;

		// Only after an upgrade from version 0.2, where every access point had a secret
		if (aps.some(ap => ap.own_secret)) {
			o = s.option(form.Flag, 'own_secret', _('Keeps its old secret'));
			o.rmempty = false;
		}

		s = map.section(form.NamedSection, 'main', 'main', _('Guest card'),
			_('What the cards show. The guest server works without it.'));

		o = s.option(form.ListValue, 'ssid_router', _('Network name (SSID)'), networks.length
			? _('The networks of this router with WPA Enterprise.')
			: _('This router has no network with WPA Enterprise yet. You can save without it: with "Automatic", the cards show its name as soon as you create it under "Network" and "Wireless".'));
		o.value('', result.automatic
			? _('Automatic (%s)').format(result.automatic) : _('Automatic: the network that uses this server'));
		networks.forEach(name => o.value(name));

		if (main.ssid && !networks.includes(main.ssid))
			o.value(main.ssid, _('%s (not found on this router)').format(main.ssid));

		o.depends('router_is_ap', '1');
		o.retain = true;

		o = s.option(form.Value, 'ssid_other', _('Network name (SSID)'),
			_('Exactly as in the settings of the access points.'));
		o.datatype = 'maxlength(32)';
		o.depends('router_is_ap', '0');
		o.retain = true;

		s = map.section(form.NamedSection, 'main', 'main', _('Guest accounts'));

		o = s.option(form.Value, 'default_days', _('Default validity (days)'));
		o.datatype = 'range(1,365)';
		o.rmempty = false;
		o = s.option(form.Value, 'max_days', _('Maximum validity (days)'));
		o.datatype = 'range(1,365)';
		o.rmempty = false;
		o = s.option(form.Value, 'session_hours', _('Session length (hours)'),
			_('After this time, a device must log in again. It does this by itself. If an access point does not disconnect a removed guest, the device can stay online this long.'));
		o.datatype = 'range(1,24)';
		o.rmempty = false;
		o = s.option(form.Value, 'retention_days', _('Delete expired guests after (days)'));
		o.datatype = 'range(0,365)';
		o.rmempty = false;

		this.map = map;

		return map.render().then(node => E('div', {}, [
			common.renderProblems(found),
			node,
			E('p', {}, [ E('a', { 'href': INSTRUCTIONS, 'target': '_blank', 'rel': 'noreferrer' },
				[ _('Instructions for the certificate, the access points and a login for hosts') ]) ])
		]));
	},

	handleSave() {
		return this.map.save(null, true).then(() => {
			const get = name => this.map.data.get('json', 'main', name) ?? '';
			const settings = { enabled: get('enabled') == '1', router_is_ap: get('router_is_ap') == '1' };

			TEXTS.forEach(name => { settings[name] = get(name).trim(); });
			NUMBERS.forEach(name => { settings[name] = Number(get(name)); });
			settings.ssid = settings.router_is_ap ? get('ssid_router') : get('ssid_other').trim();
			settings.aps = this.map.data.sections('json', 'aps').map(ap => ({
				id: ap['.name'], name: (ap.name ?? '').trim(), address: ap.address ?? '', own_secret: ap.own_secret == '1'
			}));

			return checked(callSetSettings(settings));
		}).then(() => window.location.reload()).catch(showError);
	},

	// The form only knows what was entered last
	handleReset() {
		window.location.reload();
	}
});
