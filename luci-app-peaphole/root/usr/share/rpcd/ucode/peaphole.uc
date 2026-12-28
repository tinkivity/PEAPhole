// The ubus object luci.peaphole

'use strict';

import * as api from 'peaphole.api';

return {
	'luci.peaphole': {
		list_guests: {
			call: () => api.list_guests()
		},
		add_guest: {
			args: { name: '', expires: 0, note: '' },
			call: request => api.add_guest(request.args.name, request.args.expires, request.args.note)
		},
		extend_guest: {
			args: { name: '', expires: 0 },
			call: request => api.extend_guest(request.args.name, request.args.expires)
		},
		remove_guest: {
			args: { name: '' },
			call: request => api.remove_guest(request.args.name)
		},
		get_card: {
			args: { name: '' },
			call: request => api.get_card(request.args.name)
		},
		get_connections: {
			args: { name: '' },
			call: request => api.get_connections(request.args.name)
		},
		get_status: {
			call: () => api.get_status()
		},
		get_settings: {
			call: () => api.get_settings()
		},
		get_secret: {
			call: () => api.get_secret()
		},
		get_problems: {
			call: () => api.get_problems()
		},
		set_settings: {
			args: { settings: {} },
			call: request => api.set_settings(request.args.settings)
		}
	}
};
