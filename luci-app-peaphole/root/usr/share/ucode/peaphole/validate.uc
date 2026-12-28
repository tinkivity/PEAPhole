// Input rules. Everything here also applies to values that were written to UCI by hand.

'use strict';

// In ucode, ^ and $ also match at line breaks, so a match must cover the whole string. The length is
// not part of the pattern: {1,200} takes musl hundreds of milliseconds on a slow router
function matches(value, pattern, min, max) {
	return type(value) == 'string' && length(value) >= min && length(value) <= max &&
		match(value, pattern)?.[0] === value;
}

// A whole number from text, or null
export function to_number(text) {
	return matches(text, /^[0-9]+$/, 1, 10) ? int(text) : null;
};

function in_range(value, min, max) {
	return type(value) == 'int' && value >= min && value <= max;
}

function has_control_characters(value) {
	for (let i = 0; i < length(value); i++) {
		const c = ord(value, i);

		if (c < 32 || c == 127)
			return true;
	}

	return false;
}

export function is_name(value) {
	return matches(value, /^[a-z0-9._-]+$/, 1, 32);
};

export function is_note(value) {
	return type(value) == 'string' && length(value) <= 800 && !has_control_characters(value);
};

export function is_password(value) {
	return matches(value, /^[A-Za-z0-9._-]+$/, 8, 64);
};

export function is_address(value) {
	return matches(value, /^[0-9A-Fa-f.:]+$/, 2, 45) && iptoarr(value) != null;
};

export function is_subnet(value) {
	if (type(value) != 'string')
		return false;

	const parts = split(value, '/');

	if (length(parts) > 2 || !is_address(parts[0]))
		return false;

	return length(parts) == 1 ||
		(matches(parts[1], /^[0-9]+$/, 1, 3) &&
		 in_range(int(parts[1]), 1, length(iptoarr(parts[0])) * 8));
};

// The part of a byte of an address that belongs to the prefix
export function mask_byte(value, position, prefix) {
	return value & (256 - (1 << (8 - min(max(prefix - position * 8, 0), 8))));
};

// The same address or subnet always in the same notation, so that it can be compared as text. What is
// neither stays as it is, and is refused later
export function normalize_address(value) {
	if (!is_subnet(value))
		return value;

	const parts = split(value, '/');
	const bytes = iptoarr(parts[0]);
	const all = length(bytes) * 8;
	const prefix = int(parts[1] ?? all);
	const address = arrtoip(map(bytes, (byte, i) => mask_byte(byte, i, prefix)));

	return prefix == all ? address : `${address}/${prefix}`;
};

// 0.0.0.0 and ::, which FreeRADIUS takes for every address
function is_any_address(value) {
	return !length(filter(iptoarr(split(value, '/')[0]), byte => byte != 0));
}

// Printable ASCII without space, quotes, backslash, backtick and the dollar sign
export function is_secret(value) {
	if (type(value) != 'string' || length(value) < 16 || length(value) > 64)
		return false;

	for (let i = 0; i < length(value); i++) {
		const c = ord(value, i);

		// As numbers, as older versions of xgettext cannot read a string with a backtick
		if (c < 33 || c > 126 || c in [ 34, 36, 39, 92, 96 ])
			return false;
	}

	return true;
};

// A name that people give to an access point
export function is_label(value) {
	return type(value) == 'string' && length(value) <= 64 && !has_control_characters(value);
};

export function is_path(value) {
	return matches(value, /^\/[A-Za-z0-9._\/-]+$/, 2, 200);
};

export function is_id(value) {
	return matches(value, /^[A-Za-z0-9_]+$/, 1, 64);
};

export function is_expires(value, now, max_days) {
	// One more day, so that a chosen date can include its whole last day in every time zone
	return type(value) == 'int' && value > now && value <= now + (max_days + 1) * 86400;
};

// What the guest server needs, with the names on the settings page
const LABELS = {
	listen_addr: 'Listen address',
	secret: 'Shared secret',
	aps: 'Access points',
	cert: 'Certificate',
	key: 'Private key',
	ca: 'CA certificate'
};

// Returns undefined, or the first problem as { field, message }. The page checks most of this itself. What
// only is noticed here has a reason, which the page translates
export function check_settings(settings) {
	const problem = (field, message, reason, more) => ({ field, message, reason: reason ?? '', ...(more ?? {}) });
	const optional = (value, check) => value === '' || check(value);

	if (type(settings.enabled) != 'bool')
		return problem('enabled', 'Must be true or false');

	if (type(settings.ssid) != 'string' || length(settings.ssid) > 32 || has_control_characters(settings.ssid))
		return problem('ssid', 'The network name must have at most 32 bytes');

	if (!optional(settings.secret, is_secret))
		return problem('secret', 'The shared secret needs 16 to 64 characters, without spaces, quotes, backslash, backtick and $');

	if (type(settings.router_is_ap) != 'bool')
		return problem('router_is_ap', 'Must be true or false');

	if (!is_label(settings.router_name))
		return problem('router_name', 'The name of an access point must have at most 64 bytes');

	if (!optional(settings.listen_addr, is_address))
		return problem('listen_addr', 'The listen address must be an IPv4 or IPv6 address');

	if (settings.router_is_ap && length(settings.listen_addr) && is_any_address(settings.listen_addr))
		return problem('listen_addr', 'The listen address must be the address of this router', 'any_address');

	if (!in_range(settings.listen_port, 1, 65535))
		return problem('listen_port', 'The port must be between 1 and 65535');

	if (!in_range(settings.acct_port, 1, 65535) || settings.acct_port == settings.listen_port)
		return problem('acct_port', 'The accounting port must be between 1 and 65535, and not the listen port', 'same_port');

	if (!in_range(settings.disconnect_port, 1, 65535))
		return problem('disconnect_port', 'The disconnect port must be between 1 and 65535');

	for (let field in [ 'cert', 'key', 'ca' ])
		if (!optional(settings[field], is_path))
			return problem(field, `${LABELS[field]}: must be an absolute path of letters, digits, dot, hyphen and underscore`);

	if (!in_range(settings.max_days, 1, 365))
		return problem('max_days', 'The maximum validity must be between 1 and 365 days');

	if (!in_range(settings.default_days, 1, settings.max_days))
		return problem('default_days', 'The default validity must be between 1 day and the maximum validity', 'default_days');

	if (!in_range(settings.session_hours, 1, 24))
		return problem('session_hours', 'The session length must be between 1 and 24 hours');

	if (!in_range(settings.retention_days, 0, 365))
		return problem('retention_days', 'Expired guests must be deleted after 0 to 365 days');

	if (type(settings.aps) != 'array')
		return problem('aps', 'Must be a list');

	const seen = {};

	for (let ap in settings.aps) {
		if (!is_subnet(ap?.address))
			return problem('aps', 'The address of an access point must be an IP address or a subnet');

		if (is_any_address(ap.address))
			return problem('aps', 'The address of an access point must not stand for all addresses', 'any_address');

		if (!is_label(ap.name))
			return problem('aps', 'The name of an access point must have at most 64 bytes');

		if (settings.router_is_ap && ap.address === settings.listen_addr)
			return problem('aps', `${ap.address} is this router, which is an access point already`, 'is_router');

		if (seen[ap.address])
			return problem('aps', 'Two access points have the same address', 'duplicate');

		if (!optional(ap.secret, is_secret))
			return problem('aps', `The access point ${ap.address} has a secret of its own that is not valid`);

		seen[ap.address] = true;
	}

	if (settings.enabled) {
		const missing = filter(keys(LABELS), field =>
			!length(settings[field]) && !(field == 'aps' && settings.router_is_ap));

		if (length(missing))
			return problem(missing[0], 'To switch on the guest server, also fill in: ' +
				join(', ', map(missing, field => LABELS[field])), 'missing', { fields: missing });
	}
};
