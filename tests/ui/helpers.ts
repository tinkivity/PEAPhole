import { execFileSync } from 'node:child_process';
import { devices, expect } from '@playwright/test';
import type { Browser, Page } from '@playwright/test';

export const ROOT = { name: 'root', password: 'example-root-password' };
export const HOST = { name: 'host', password: 'example-host-password' };

const START = '/cgi-bin/luci/';
const GUESTS = '/cgi-bin/luci/admin/services/peaphole/guests';
const SETTINGS = '/cgi-bin/luci/admin/services/peaphole/settings';

// LuCI reports this when somebody leaves a page that is still loading something
const CANCELED = 'Error: XHR request aborted by browser';

// Logs in, and collects the errors that the pages report from then on. To open a page of PEAPhole,
// log in there: LuCI's start page would still be loading, and report canceled requests as errors
async function logInAt(page: Page, path: string, user: { name: string; password: string }): Promise<string[]> {
	const errors: string[] = [];

	await page.goto(path);
	await page.locator('input[name=luci_username]').fill(user.name);
	await page.locator('input[name=luci_password]').fill(user.password);
	page.on('pageerror', error => {
		if (error.message != CANCELED)
			errors.push(error.message);
	});
	await page.locator('input[name=luci_password]').press('Enter');
	await expect(page.locator('input[name=luci_password]')).toHaveCount(0);

	return errors;
}

// A page on a phone. LuCI's layout for phones depends on the size of the device, not of the window
export async function openPhone(browser: Browser, baseURL: string | undefined): Promise<Page> {
	const context = await browser.newContext({
		...devices['iPhone SE'],
		// Otherwise the screen size from playwright.config.ts applies
		screen: devices['iPhone SE'].viewport,
		baseURL, locale: 'en-US', timezoneId: 'Europe/Berlin'
	});

	context.setDefaultTimeout(7_000);

	return context.newPage();
}

async function call(page: Page, session: string, object: string, method: string, params: object) {
	const response = await page.request.post('/ubus', {
		data: { jsonrpc: '2.0', id: 1, method: 'call', params: [ session, object, method, params ] }
	});

	return (await response.json()).result?.[1];
}

function python(code: string): void {
	execFileSync('python3', [ '-c', `from router import *; ${code}` ], { env: { ...process.env, PYTHONPATH: 'tests' } });
}

// Reports a connection like an access point. The words are the arguments of report() in tests/router.py
export function report(words: string): void {
	python(`assert report(${words}), "no answer"`);
}

// Like an access point that has a different shared secret
export function refuse(): void {
	python('assert not report(START, secret="Another-Secret-0123456789"), "accepted"');
}

// The access point that sends these reports
export const REPORTER = { name: 'Bedroom', address: '192.168.1.2' };

// One access point and no guests, also after a test that failed
export async function resetRouter(page: Page, { more = [], settings = {} }: {
	more?: { name: string; address: string }[]; settings?: Record<string, unknown>;
} = {}): Promise<void> {
	const session = (await call(page, '0'.repeat(32), 'session', 'login', { username: ROOT.name, password: ROOT.password })).ubus_rpc_session;

	for (const guest of (await call(page, session, 'luci.peaphole', 'list_guests', {})).guests)
		await call(page, session, 'luci.peaphole', 'remove_guest', { name: guest.name });

	const result = await call(page, session, 'luci.peaphole', 'set_settings', { settings: {
		enabled: true, session_hours: 8, secret: 'Example-Secret-0123456789', ssid: 'Example Guest', router_is_ap: false,
		router_name: '', aps: [ { name: 'Office', address: '192.0.2.10' }, ...more ], ...settings
	} });
	expect(result).toEqual({ ok: true });
}

export function logIn(page: Page, user: { name: string; password: string }): Promise<string[]> {
	return logInAt(page, START, user);
}

export async function openGuests(page: Page): Promise<void> {
	await page.goto(GUESTS);
	await expect(page.getByRole('heading', { name: 'Guests' })).toBeVisible();
}

export async function logInToGuests(page: Page): Promise<string[]> {
	const errors = await logInAt(page, GUESTS, ROOT);

	await expect(page.getByRole('heading', { name: 'Guests' })).toBeVisible();

	return errors;
}

export async function logInToSettings(page: Page): Promise<string[]> {
	const errors = await logInAt(page, SETTINGS, ROOT);

	await expect(page.getByRole('heading', { name: 'PEAPhole settings' })).toBeVisible();

	return errors;
}

export async function openSettings(page: Page): Promise<void> {
	await page.goto(SETTINGS);
	await expect(page.getByRole('heading', { name: 'PEAPhole settings' })).toBeVisible();
}

// Saves the settings and waits until the page is loaded again
export async function saveSettings(page: Page): Promise<void> {
	await Promise.all([
		page.waitForEvent('load', { timeout: 20_000 }),
		page.getByRole('button', { name: 'Save' }).click()
	]);
	await expect(page.getByRole('heading', { name: 'PEAPhole settings' })).toBeVisible();
}

export async function addGuest(page: Page, name: string, validity: string, note = ''): Promise<void> {
	await page.getByRole('button', { name: 'Add guest' }).click();
	await page.getByLabel('User name').fill(name);
	await page.getByLabel('Valid for').selectOption({ label: validity });
	await page.getByLabel('Note (optional)').fill(note);
	await page.getByLabel('Note (optional)').press('Enter');
	await expect(page.locator('.peaphole-card')).toBeVisible();
}

export function guestRow(page: Page, name: string) {
	return page.locator('#peaphole-list tr').filter({ has: page.locator('strong', { hasText: new RegExp(`^${name}$`) }) });
}
