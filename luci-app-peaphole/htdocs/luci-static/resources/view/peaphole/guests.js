'use strict';
'require view';
'require dom';
'require poll';
'require rpc';
'require ui';
'require peaphole.common as common';

const callListGuests = rpc.declare({ object: 'luci.peaphole', method: 'list_guests', reject: true });
const callGetStatus = rpc.declare({ object: 'luci.peaphole', method: 'get_status', reject: true });
const callAddGuest = rpc.declare({
	object: 'luci.peaphole', method: 'add_guest', params: [ 'name', 'expires', 'note' ], reject: true
});
const callExtendGuest = rpc.declare({
	object: 'luci.peaphole', method: 'extend_guest', params: [ 'name', 'expires' ], reject: true
});
const callRemoveGuest = rpc.declare({
	object: 'luci.peaphole', method: 'remove_guest', params: [ 'name' ], reject: true
});
const callGetCard = rpc.declare({
	object: 'luci.peaphole', method: 'get_card', params: [ 'name' ], reject: true
});

// Only for administrators
const callGetConnections = rpc.declare({
	object: 'luci.peaphole', method: 'get_connections', params: [ 'name' ], reject: true
});

const HOUR = 3600;
const DAY = 24 * HOUR;
const REFRESH_SECONDS = 10;
const PROBLEMS_SECONDS = 30;
const CERTIFICATE_WARNING_DAYS = 60;

const CARD_STYLE = `
	.peaphole-card dl { margin: 1em 0 }
	.peaphole-card li { list-style: disc; color: inherit; margin-bottom: .4em }
	.peaphole-card dt { font-weight: bold; margin-top: .6em }
	.peaphole-card dd { margin: 0; overflow-wrap: anywhere }
	.peaphole-card .peaphole-login { font-family: monospace; font-size: 1.35em }
	.peaphole-card .peaphole-fingerprint { font-family: monospace }
	@media print {
		body > *:not(#modal_overlay), .peaphole-card .right { display: none !important }
		body, #modal_overlay, .peaphole-card {
			position: static !important; overflow: visible !important; width: auto !important;
			max-width: none !important; margin: 0 !important; box-shadow: none !important;
			border: 0 !important; background: #fff !important; color: #000 !important
		}
		.peaphole-card * { color: #000 !important }
	}`;

function errorText(result) {
	switch (result.error) {
	case 'invalid_name':
		return _('A name has 1 to 32 characters: lowercase letters, digits, dots, hyphens and underscores.');
	case 'invalid_note':
		return _('The note is too long.');
	case 'invalid_expires':
		return _('The end date must be in the future and within the maximum validity.');
	case 'exists':
		return _('There is already a guest with this name.');
	case 'not_found':
		return _('This guest does not exist anymore.');
	case 'disabled':
		return _('The guest server is switched off.');
	case 'stopped':
		return _('The guest server is stopped. An administrator can start it.');
	case 'invalid_settings':
	case 'cert_invalid':
	case 'check_failed':
	case 'start_failed':
		return _('Nothing was changed. The guest server did not accept the change. An administrator finds the reason in the system log.');
	case 'save_failed':
		return _('Nothing was changed. The router could not save the change.');
	default:
		return common.errorText(result);
	}
}

const checked = promise => common.checked(promise, errorText);

function formatDate(seconds) {
	return new Date(seconds * 1000).toLocaleString(undefined, {
		year: 'numeric', month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit'
	});
}

function formatDuration(seconds) {
	const minutes = Math.floor(seconds / 60);

	if (minutes < 1)
		return _('less than a minute');

	return (minutes < 60) ? _('%d min').format(minutes) : _('%d h %d min').format(minutes / 60, minutes % 60);
}

function toInputDate(date) {
	return '%04d-%02d-%02d'.format(date.getFullYear(), date.getMonth() + 1, date.getDate());
}

// The last second of a day in the time zone of this device
function endOfDay(inputDate) {
	const parts = inputDate.split('-').map(Number);

	return (parts.length == 3)
		? Math.floor(new Date(parts[0], parts[1] - 1, parts[2], 23, 59, 59).getTime() / 1000)
		: NaN;
}

// The end of a guest's access from a date field. Throws if it is not possible
function readDate(input, status, now) {
	const expires = endOfDay(input.value);

	if (!(expires > now && expires <= now + (status.max_days + 1) * DAY))
		throw new Error(errorText({ error: 'invalid_expires' }));

	return expires;
}

function dateInput(id, status, now, days) {
	return E('input', {
		'id': id,
		'type': 'date',
		'class': 'cbi-input-text',
		'min': toInputDate(new Date(now * 1000)),
		'max': toInputDate(new Date((now + status.max_days * DAY) * 1000)),
		'value': toInputDate(new Date((now + Math.min(days, status.max_days) * DAY) * 1000))
	});
}

function field(id, title, input, description) {
	return E('div', { 'class': 'cbi-value' }, [
		E('label', { 'class': 'cbi-value-title', 'for': id }, [ title ]),
		E('div', { 'class': 'cbi-value-field' }, [
			input,
			description ? E('div', { 'class': 'cbi-value-description' }, [ description ]) : ''
		])
	]);
}

return view.extend({
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	load() {
		return ui.menu.load().then(menu => {
			// Only administrators see the settings, the connections and problems with access points
			this.isAdministrator = !!menu?.children?.admin?.children?.services?.children?.peaphole?.children?.settings?.satisfied;

			return Promise.all([
				checked(callListGuests()), checked(callGetStatus()), this.isAdministrator ? common.loadProblems() : [], menu
			]);
		});
	},

	render([ list, status, found, menu ]) {
		this.writable = L.hasViewPermission();
		// LuCI's own menu entry needs rights that a host does not have
		this.needsLogout = !menu?.children?.admin?.children?.logout?.satisfied;
		this.content = E('div', { 'id': 'peaphole-guests' });
		this.show(list, status, found);
		poll.add(() => this.refreshList().catch(() => {}), REFRESH_SECONDS);

		if (this.isAdministrator)
			poll.add(() => this.refreshProblems().catch(() => {}), PROBLEMS_SECONDS);

		return this.content;
	},

	refresh() {
		return this.load().then(([ list, status, found ]) => this.show(list, status, found));
	},

	// Changes only what differs, as somebody may be using a button or reading a dialog
	refreshList() {
		return checked(callListGuests()).then(list => {
			let differs = list.guests.length != Object.keys(this.rows).length;

			for (const guest of list.guests) {
				const row = this.rows[guest.name];

				if (!row || row.guest.expires != guest.expires || row.guest.note != guest.note) {
					differs = true;
					continue;
				}

				// The buttons use the same object
				Object.assign(row.guest, guest);
				dom.content(row.connection, [ ...this.onlineContent(row.guest) ]);
				dom.content(row.status, [ this.statusText(row.guest.expires) ]);
			}

			// Somebody else has changed the list, or it was changed in another window
			const busy = document.body.classList.contains('modal-overlay-active') || this.content.contains(document.activeElement);

			return (differs && !busy) ? this.refresh() : null;
		});
	},

	refreshProblems() {
		return common.loadProblems().then(found => {
			const next = common.renderProblems(found);

			// Screen readers would read them again
			if (next.textContent != this.problems.textContent) {
				this.problems.replaceWith(next);
				this.problems = next;
			}
		});
	},

	// The router's time, which decides when an account ends
	now() {
		return Math.floor(Date.now() / 1000 + this.clockOffset);
	},

	show(list, status, found) {
		this.status = status;
		this.clockOffset = status.now - Date.now() / 1000;

		dom.content(this.content, [
			E('h2', {}, [ _('Guests') ]),
			E('div', { 'class': 'cbi-map-descr' },
				[ _('Every guest logs in to the guest Wi-Fi with a user name and password of their own.') ]),
			this.renderWarnings(status),
			this.problems = common.renderProblems(found),
			E('div', { 'class': 'cbi-section' }, [
				this.renderGuests(list.guests),
				E('div', { 'class': 'cbi-section-create' }, [
					E('button', {
						'class': 'btn cbi-button cbi-button-add important',
						'click': ui.createHandlerFn(this, 'openAdd'),
						'disabled': (this.writable && status.enabled) ? null : true
					}, [ _('Add guest') ])
				])
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, [ _('Status') ]),
				this.renderStatus(status, list.reports)
			]),
			this.needsLogout
				? E('a', { 'class': 'btn cbi-button', 'href': L.url('admin/services/peaphole/logout') }, [ _('Log out') ])
				: ''
		]);
	},

	renderWarnings(status) {
		const warnings = [];
		const daysLeft = status.cert ? (status.cert.not_after - status.now) / DAY : null;

		if (!status.enabled)
			warnings.push(_('The guest server is switched off. An administrator can set it up and switch it on under "Settings".'));
		else if (!status.running)
			warnings.push(_('The guest server is not running. Guests cannot log in.'));

		if (status.enabled && !status.ssid)
			warnings.push(status.router_is_ap
				? _('The cards do not show the name of the Wi-Fi network yet. It appears as soon as one Wi-Fi network of this router uses the guest server. If there are several, an administrator can choose one under "Settings".')
				: _('The cards do not show the name of the Wi-Fi network yet. An administrator can enter it under "Settings".'));

		if (status.enabled && status.check === false)
			warnings.push(_('The saved configuration cannot be used. If the guest server is running, it still uses the previous one.'));

		if (daysLeft != null && daysLeft <= 0)
			warnings.push(_('The server certificate has expired. Devices may refuse to log in.'));
		else if (daysLeft != null && daysLeft < 1)
			warnings.push(_('The server certificate expires on %s.').format(formatDate(status.cert.not_after)));
		else if (daysLeft != null && daysLeft < CERTIFICATE_WARNING_DAYS)
			warnings.push(N_(Math.floor(daysLeft), 'The server certificate expires in %d day.', 'The server certificate expires in %d days.').format(daysLeft));

		return E('div', {}, [ ...warnings.map(text => E('div', { 'class': 'alert-message warning' }, [ text ])) ]);
	},

	renderStatus(status, reports) {
		const rows = [
			[ _('Guest server'), !status.enabled ? _('Switched off') : status.running ? _('Running') : _('Not running') ],
			[ _('Last configuration check'),
				status.check == null ? _('None yet') : status.check ? _('Successful') : _('Failed') ],
			[ _('Server certificate'),
				status.cert ? _('%s, valid until %s').format(status.cert.name, formatDate(status.cert.not_after)) : _('None') ],
			[ _('Reports from access points'),
				reports ? _('Received') : _('None yet. To see who is online, set the accounting server in the access points.') ],
			[ _('System clock'), status.clock ? _('Synchronized') : _('Not confirmed as synchronized') ]
		];

		return E('table', { 'class': 'table' }, [ ...rows.map(row => E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td left', 'width': '33%' }, [ row[0] ]),
			E('td', { 'class': 'td left' }, [ row[1] ])
		])) ]);
	},

	renderGuests(guests) {
		const titles = [ _('Name'), _('Valid until'), _('Status'), _('Connection'), '' ];

		// Without a prototype, as a guest can have a name like "constructor"
		this.rows = Object.create(null);

		if (!guests.length)
			return E('p', {}, [ E('em', {}, [ _('There are no guests yet.') ]) ]);

		return E('table', { 'class': 'table', 'id': 'peaphole-list' }, [
			E('tr', { 'class': 'tr table-titles' }, [ ...titles.map(title => E('th', { 'class': 'th' }, [ title ])) ]),
			...[ ...guests ].sort((a, b) => a.name < b.name ? -1 : 1).map(guest => this.renderGuest(guest, titles))
		]);
	},

	renderGuest(guest, titles) {
		const status = E('td', { 'class': 'td', 'data-title': titles[2] }, [ this.statusText(guest.expires) ]);
		const connection = E('td', { 'class': 'td', 'data-title': titles[3] }, [ ...this.onlineContent(guest) ]);

		this.rows[guest.name] = { guest, status, connection };

		return E('tr', { 'class': 'tr' }, [
			E('td', { 'class': 'td', 'data-title': titles[0] }, [
				E('strong', {}, [ guest.name ]),
				guest.note ? E('div', {}, [ E('small', {}, [ guest.note ]) ]) : ''
			]),
			E('td', { 'class': 'td', 'data-title': titles[1] }, [ formatDate(guest.expires) ]),
			status,
			connection,
			E('td', { 'class': 'td cbi-section-actions' }, [ E('div', {}, [
				...(this.isAdministrator ? [
					this.renderAction(_('History'), 'cbi-button-action', 'openConnections', guest, true),
					' '
				] : []),
				this.renderAction(_('Card'), 'cbi-button-action', 'openCard', guest),
				' ',
				this.renderAction(_('Extend'), 'cbi-button-edit', 'openExtend', guest),
				' ',
				this.renderAction(_('Remove'), 'cbi-button-remove', 'openRemove', guest)
			]) ])
		]);
	},

	onlineContent(guest) {
		if (guest.online)
			return [ E('strong', {}, [
				(guest.online == 1) ? _('Online') : N_(guest.online, 'Online with %d device', 'Online with %d devices').format(guest.online)
			]) ];

		return [ guest.last_seen ? _('Last seen %s').format(formatDate(guest.last_seen)) : '–' ];
	},

	renderAction(text, style, handler, guest, always) {
		return E('button', {
			'class': 'btn cbi-button ' + style,
			'aria-label': '%s: %s'.format(text, guest.name),
			'click': ui.createHandlerFn(this, handler, guest),
			'disabled': (this.writable || always) ? null : true
		}, [ text ]);
	},

	statusText(expires) {
		const now = this.now();

		if (expires <= now)
			return _('Expired');

		return (expires <= endOfDay(toInputDate(new Date(now * 1000)))) ? _('Expires today') : _('Active');
	},

	// A dialog with an error line. onConfirm returns a promise. If it fails, the dialog stays open
	openDialog(title, content, button, style, onConfirm) {
		const error = E('div', { 'class': 'alert-message warning', 'role': 'alert', 'style': 'display:none' });
		const submit = ui.createHandlerFn(this, () => {
			error.style.display = 'none';

			return onConfirm().catch(e => {
				error.textContent = e.message;
				error.style.display = '';
			});
		});
		const confirm = E('button', { 'class': 'btn cbi-button important ' + style, 'click': submit }, [ button ]);
		const dialog = ui.showModal([ title ], [
			...content,
			error,
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn cbi-button', 'click': ui.hideModal }, [ _('Cancel') ]),
				' ',
				confirm
			])
		]);

		dialog.querySelectorAll('input').forEach(input => input.addEventListener('keydown', ev => {
			if (ev.key == 'Enter')
				confirm.click();
		}));
		(dialog.querySelector('input') ?? confirm).focus();
	},

	openAdd() {
		const status = this.status;
		const now = this.now();
		const preset = status.default_days * DAY;
		const presets = [ [ HOUR, _('1 hour') ], [ DAY, _('1 day') ], [ 7 * DAY, _('1 week') ], [ 30 * DAY, _('1 month') ] ]
			.filter(([ seconds ]) => seconds <= status.max_days * DAY);

		if (!presets.some(([ seconds ]) => seconds == preset))
			presets.push([ preset, N_(status.default_days, '%d day', '%d days').format(status.default_days) ]);

		presets.sort((a, b) => a[0] - b[0]);

		const name = E('input', {
			'id': 'peaphole-name', 'type': 'text', 'class': 'cbi-input-text', 'maxlength': 32,
			'autocapitalize': 'none', 'autocorrect': 'off', 'autocomplete': 'off', 'spellcheck': 'false'
		});
		const note = E('input', {
			'id': 'peaphole-note', 'type': 'text', 'class': 'cbi-input-text', 'maxlength': 200, 'autocomplete': 'off'
		});
		const date = dateInput('peaphole-date', status, now, status.default_days);
		const dateField = field('peaphole-date', _('Last day'), date);
		const validity = E('select', {
			'id': 'peaphole-validity', 'class': 'cbi-input-select',
			'change': () => { dateField.style.display = validity.value ? 'none' : ''; }
		}, [
			...presets.map(([ seconds, text ]) => E('option', {
				'value': seconds, 'selected': (seconds == preset) ? '' : null
			}, [ text ])),
			E('option', { 'value': '' }, [ _('Until a date') ])
		]);

		dateField.style.display = 'none';

		this.openDialog(_('Add guest'), [
			field('peaphole-name', _('User name'), name,
				_('Lowercase letters, digits, dots, hyphens and underscores.')),
			field('peaphole-validity', _('Valid for'), validity),
			dateField,
			field('peaphole-note', _('Note (optional)'), note)
		], _('Add guest'), 'cbi-button-add', async () => {
			const expires = validity.value ? this.now() + Number(validity.value) : readDate(date, status, this.now());

			return checked(callAddGuest(name.value, expires, note.value.trim())).then(result => {
				this.showCard(result.card);

				return this.refresh();
			});
		});
	},

	openExtend(guest) {
		const now = this.now();
		const days = Math.max(this.status.default_days, (guest.expires - now) / DAY);
		const date = dateInput('peaphole-date', this.status, now, days);
		const earlier = E('p', { 'role': 'status' });

		date.addEventListener('input', () => {
			dom.content(earlier, [ endOfDay(date.value) < guest.expires
				? _('This ends the access earlier. Devices that are online are disconnected, and can log in again until the new end.') : '' ]);
		});

		this.openDialog(_('Change the end date of %s').format(guest.name), [
			E('p', {}, [ _('Now valid until %s. The password stays the same.').format(formatDate(guest.expires)) ]),
			field('peaphole-date', _('New last day'), date),
			earlier
		], _('Save'), 'cbi-button-save', async () => {
			const expires = readDate(date, this.status, this.now());

			return checked(callExtendGuest(guest.name, expires)).then(result => {
				this.showStillOnline(result, guest, false);

				return this.refresh();
			});
		});
	},

	openRemove(guest) {
		this.openDialog(_('Remove %s?').format(guest.name), [
			guest.online ? E('p', {}, [ E('strong', {}, [ _('%s is online at the moment.').format(guest.name) ]) ]) : '',
			E('p', {}, [ _('All devices of this guest are disconnected and cannot log in again.') ])
		], _('Remove'), 'cbi-button-negative', () => checked(callRemoveGuest(guest.name)).then(result => {
			this.showStillOnline(result, guest, true);

			return this.refresh();
		}));
	},

	// After a change that ends connections. Closes the dialog, or says what could not be disconnected
	showStillOnline(result, guest, removed) {
		if (!result.still_online) {
			ui.hideModal();

			return;
		}

		ui.showModal([ _('%s may still be online').format(guest.name) ], [
			E('p', {}, [ removed
				? _('%s is removed and cannot log in again.').format(guest.name)
				: _('The new end date of %s is saved.').format(guest.name) ]),
			E('p', {}, [ _('But an access point did not confirm that it disconnected the device. Without that, the device can stay online until %s at most.').format(formatDate(result.until)) ]),
			E('p', {}, [ _('An administrator finds the device and the access point in the system log. The README describes how access points allow PEAPhole to disconnect devices.') ]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn cbi-button', 'click': ui.hideModal }, [ _('Close') ])
			])
		]);
	},

	openConnections(guest) {
		return checked(callGetConnections(guest.name))
			.then(result => ui.showModal([ _('Connections of %s').format(guest.name) ], [
				this.renderConnections(result.connections),
				E('p', {}, [ E('small', {}, [ _('Kept for 30 days at most, and only until the router restarts.') ]) ]),
				E('div', { 'class': 'right' }, [
					E('button', { 'class': 'btn cbi-button', 'click': ui.hideModal }, [ _('Close') ])
				])
			], 'cbi-modal', 'peaphole-connections'))
			.catch(e => ui.addNotification(null, E('p', {}, [ e.message ]), 'error'));
	},

	renderConnections(connections) {
		const titles = [ _('From'), _('Until'), _('Device'), _('Access point'), _('Data') ];
		const until = c => {
			if (c.kind == 'login')
				return [ _('Unknown, as the access point does not report it') ];

			if (c.kind == 'refused')
				return [ E('strong', {}, [ (c.reason == 'expired') ? _('Login refused: expired') : _('Login refused: wrong password') ]),
					(c.count > 1) ? ' ' + N_(c.count, '(%d time)', '(%d times)').format(c.count) : '' ];

			return [
				c.end ? formatDate(c.end) : E('strong', {}, [ _('Online') ]),
				E('div', {}, [ E('small', {}, [ formatDuration((c.end || this.now()) - c.start) ]) ])
			];
		};

		if (!connections.length)
			return E('p', {}, [ E('em', {}, [ _('No connections since the router started.') ]) ]);

		return E('div', { 'style': 'max-height: 60vh; overflow: auto' }, [ E('table', { 'class': 'table' }, [
			E('tr', { 'class': 'tr table-titles' }, [ ...titles.map(title => E('th', { 'class': 'th' }, [ title ])) ]),
			...connections.map(c => E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td', 'data-title': titles[0] }, [ formatDate(c.start) ]),
				E('td', { 'class': 'td', 'data-title': titles[1] }, [ ...until(c) ]),
				E('td', { 'class': 'td', 'data-title': titles[2] }, [
					c.device_name || c.device || '–',
					c.device_name ? E('div', {}, [ E('small', {}, [ c.device ]) ]) : ''
				]),
				E('td', { 'class': 'td', 'data-title': titles[3] }, [
					c.ap_name || (c.router ? _('This router') : c.ap),
					E('div', {}, [ E('small', {}, [
						[ c.network, (c.ap_name || c.router) ? c.ap : '' ].filter(text => text).join(', ')
					]) ])
				]),
				E('td', { 'class': 'td', 'data-title': titles[4] }, [ (c.kind == 'session') ? '↓ %1024mB ↑ %1024mB'.format(c.downloaded, c.uploaded) : '–' ])
			]))
		]) ]);
	},

	openCard(guest) {
		return checked(callGetCard(guest.name))
			.then(result => this.showCard(result.card))
			.catch(e => ui.addNotification(null, E('p', {}, [ e.message ]), 'error'));
	},

	showCard(card) {
		const lines = [
			[ _('Wi-Fi network'), card.ssid ],
			[ _('User name'), card.name, 'peaphole-login' ],
			[ _('Password'), card.password, 'peaphole-login' ],
			[ _('Valid until'), formatDate(card.expires) ],
			[ _('Name of the certificate'), card.cert_name ],
			[ _('SHA-256 fingerprint of the certificate'), card.cert_fingerprint.replace(/:/g, ' '), 'peaphole-fingerprint' ]
		];

		// The password must not stay in the page
		const close = () => {
			ui.hideModal();
			dom.content(dialog, []);
		};
		const dialog = ui.showModal([ _('Your access to the guest Wi-Fi') ], [
			E('style', {}, [ CARD_STYLE ]),
			E('dl', {}, [ ...lines.filter(line => line[1]).flatMap(line => [
				E('dt', {}, [ line[0] ]),
				E('dd', { 'class': line[2] ?? null }, [ line[1] ])
			]) ]),
			E('ul', {}, [
				E('li', {}, [ _('Choose the Wi-Fi network and type the user name and the password.') ]),
				E('li', {}, [ _('iPhone and iPad: On the first login, the certificate is shown as "Not Trusted". This is expected. Compare its name and fingerprint (under "More Details") with this card. Tap "Trust" only if they are the same.') ]),
				E('li', {}, [ _('Android 13 or later: Your phone asks whether to trust this network. Compare the certificate with this card before you agree.') ]),
				E('li', {}, [ _('Older Android versions may need the CA certificate installed first. Ask your host.') ])
			]),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn cbi-button', 'click': close }, [ _('Close') ]),
				' ',
				E('button', { 'class': 'btn cbi-button cbi-button-action important', 'click': () => window.print() }, [ _('Print') ])
			])
		], 'peaphole-card');
	}
});
