'use strict';
'require baseclass';
'require rpc';

// Only for administrators
const callGetProblems = rpc.declare({ object: 'luci.peaphole', method: 'get_problems', reject: true });

function nameOf({ ap, ap_name, router }) {
	if (router)
		return ap_name ? _('%s (this router)').format(ap_name) : _('This router');

	return ap_name ? '%s (%s)'.format(ap_name, ap) : ap;
}

function textOf(problem) {
	const time = new Date(problem.time * 1000).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' });

	switch (problem.kind) {
	case 'config':
		return _('The saved configuration cannot be used: %s').format(problem.message);
	case 'secret':
		return _('Access point %s uses a different shared secret, so guests cannot log in there. Last seen at %s.').format(nameOf(problem), time);
	case 'unknown':
		return _('%s asks for logins, but is not in the list of access points. If it is one of yours, add it under "Settings". Last seen at %s.').format(problem.ap, time);
	case 'router_off':
		return _('This router sends out the Wi-Fi network "%s", which uses the guest server. Tick "This router is an access point" under "Settings". The router does not belong in the list of other access points.').format(problem.network);
	case 'wifi_server':
		return _('The Wi-Fi network "%s" of this router uses another RADIUS authentication server, not the listen address.').format(problem.network);
	case 'wifi_port':
		return _('The Wi-Fi network "%s" of this router uses another RADIUS authentication port, not the listen port.').format(problem.network);
	case 'wifi_secret':
		return _('The Wi-Fi network "%s" of this router uses a different RADIUS authentication secret. Guests cannot log in. Copy the shared secret from "Settings" to it.').format(problem.network);
	case 'wifi_accounting':
		return _('The Wi-Fi network "%s" of this router does not report who is online. Check its RADIUS accounting server, port and secret.').format(problem.network);
	case 'wifi_none':
		return _('No Wi-Fi network of this router uses the guest server. In the settings of the guest network, enter the listen address as RADIUS authentication server and RADIUS accounting server.');
	case 'wifi_missing':
		return _('The cards show the network name "%s", but this router has no such network with WPA Enterprise.').format(problem.network);
	default:
		return problem.kind;
	}
}

// Turns an error in the answer into an exception with a text for the page
function checked(promise, errorText) {
	return promise.then(result => {
		if (result.error)
			throw new Error(errorText(result));

		return result;
	});
}

return baseclass.extend({
	checked,

	// For errors that both pages treat in the same way
	errorText(result) {
		return (result.error == 'internal')
			? _('Something went wrong. An administrator finds the reason in the system log.')
			: _('Unexpected error: %s').format(result.message ?? result.error);
	},

	loadProblems() {
		return checked(callGetProblems(), this.errorText).then(result => result.problems);
	},

	renderProblems(problems) {
		return E('div', { 'class': 'peaphole-problems' }, [
			...problems.map(problem => E('div', { 'class': 'alert-message warning' }, [ textOf(problem) ]))
		]);
	}
});
