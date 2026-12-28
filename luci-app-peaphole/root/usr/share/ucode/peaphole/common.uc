// What several modules need

'use strict';

export const RUN = '/var/run/peaphole';

// The result of a method that did not work. Hosts can see the message. "more" may have a field of the
// settings, and the reason, which the page translates
export function failure(error, message, more) {
	return { error, message, ...(more ?? {}) };
};

// Runs a program without a shell command line: the words are passed on as they are
export function run(words) {
	return system([ 'sh', '-c', 'exec "$@" >/dev/null 2>&1 </dev/null', 'sh', ...words ]) == 0;
};

export function log(priority, message) {
	run([ 'logger', '-t', 'peaphole', '-p', `daemon.${priority}`, '--', message ]);
};
