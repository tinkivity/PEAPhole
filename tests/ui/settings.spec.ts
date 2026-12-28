import { expect, test } from '@playwright/test';
import { addGuest, logInToSettings, openGuests, openSettings, resetRouter, saveSettings } from './helpers.ts';

test.beforeEach(({ page }) => resetRouter(page));

// A request may still be on its way at the end of a test
test.afterEach(({ page }) => page.unrouteAll({ behavior: 'ignoreErrors' }));

test('settings are saved, and refused ones are explained', async ({ page }) => {
	const errors = await logInToSettings(page);
	await expect(page.locator('input[value="192.0.2.10"]')).toBeVisible();

	// The secret is hidden, until the button next to it is used
	const secret = page.locator('#cbi-json-main-secret input');

	await expect(secret).toHaveAttribute('type', 'password');
	await page.locator('#cbi-json-main-secret button').click();
	await expect(secret).toHaveAttribute('type', 'text');
	await expect(secret).toHaveValue('Example-Secret-0123456789');

	// Refused by the router
	await page.getByLabel('CA certificate').fill('/etc/peaphole/other-ca.pem');
	await page.getByRole('button', { name: 'Save' }).click();
	await expect(page.locator('.alert-message.error')).toContainText('not issued by this CA');

	// Missing settings are named
	await page.getByLabel('Private key').fill('');
	await page.getByLabel('CA certificate').fill('');
	await page.getByRole('button', { name: 'Save' }).click();
	await expect(page.locator('.alert-message').filter({ hasText: 'also fill in: Private key, CA certificate' })).toBeVisible();
	await page.getByLabel('Private key').fill('/etc/peaphole/server.key');

	// Saved, together with a second access point
	await page.getByLabel('CA certificate').fill('/etc/peaphole/ca.pem');
	await page.getByLabel('Session length (hours)').fill('4');
	await page.getByRole('button', { name: 'Add access point' }).click();
	const row = page.locator('.cbi-section-table-row').nth(1);
	await row.locator('input[type=text]').nth(0).fill('Bedroom');
	await row.locator('input[type=text]').nth(1).fill('192.0.2.11');
	await saveSettings(page);
	await expect(page.getByLabel('Session length (hours)')).toHaveValue('4');
	await expect(page.locator('.cbi-section-table-row')).toHaveCount(2);
	await expect(page.locator('input[value="Bedroom"]')).toBeVisible();

	// Remove the first one and add another
	await page.locator('.cbi-section-table-row').first().getByRole('button', { name: 'Delete' }).click();
	await expect(page.locator('.cbi-section-table-row')).toHaveCount(1);
	await page.getByRole('button', { name: 'Add access point' }).click();
	await expect(page.locator('.cbi-section-table-row')).toHaveCount(2);
	await row.locator('input[type=text]').nth(1).fill('192.0.2.10');
	await saveSettings(page);
	await expect(page.locator('.cbi-section-table-row')).toHaveCount(2);
	await expect(page.locator('input[value="Bedroom"]')).toBeVisible();
	expect(errors).toEqual([]);
});

test('this router as the access point, and the name on the cards', async ({ page }) => {
	const errors = await logInToSettings(page);
	const router = page.locator('#cbi-json-main-router_is_ap input[type=checkbox]');
	const list = page.locator('#cbi-json-main-ssid_router select');
	const text = page.locator('#cbi-json-main-ssid_other input');

	// Another access point: any name can be typed
	await expect(list).toBeHidden();
	await expect(text).toHaveValue('Example Guest');
	await text.fill('Example Elsewhere');
	await saveSettings(page);
	await expect(text).toHaveValue('Example Elsewhere');

	// This router: its own networks with WPA Enterprise, and the old value
	await router.setChecked(true);
	await expect(text).toBeHidden();
	await expect(list.locator('option')).toHaveText([ 'Automatic (Example Guest)', 'Example Guest', 'Example Elsewhere (not found on this router)' ]);
	await list.selectOption('Example Guest');
	await page.getByLabel('Name of this access point').fill('Hall');

	await page.locator('.cbi-section-table-row').getByRole('button', { name: 'Delete' }).click();

	await saveSettings(page);
	await expect(router).toBeChecked();
	await expect(list).toHaveValue('Example Guest');
	await expect(page.getByLabel('Name of this access point')).toHaveValue('Hall');

	// Without a choice, the cards show the network that uses this server
	await list.selectOption({ label: 'Automatic (Example Guest)' });
	await saveSettings(page);
	await expect(list).toHaveValue('');
	await openGuests(page);
	await expect(page.locator('#peaphole-guests')).not.toContainText('The cards do not show');
	await addGuest(page, 'exampleguest', '1 day');
	await expect(page.locator('.peaphole-card')).toContainText('Example Guest');
	expect(errors).toEqual([]);
});

test('where this router belongs is explained', async ({ page }) => {
	const errors = await logInToSettings(page);
	const router = page.locator('#cbi-json-main-router_is_ap input[type=checkbox]');
	const rows = page.locator('.cbi-section-table-row:not(.placeholder)');
	const alert = page.locator('.alert-message');

	await expect(page.locator('#maincontent')).toContainText('If only this router does, leave the list empty.');
	await expect(page.locator('#cbi-json-main-router_is_ap')).toContainText('you do not have to add any access point below');

	// The Wi-Fi network of this router uses the guest server already
	await expect(alert.filter({ hasText: 'This router sends out the Wi-Fi network "Example Guest"' })).toBeVisible();

	// Neither the switch nor the list
	await rows.first().getByRole('button', { name: 'Delete' }).click();
	await expect(rows).toHaveCount(0);
	await expect(page.getByText('None are needed if only this router sends out the guest Wi-Fi.')).toBeVisible();
	await page.getByRole('button', { name: 'Save' }).click();
	await expect(alert.filter({ hasText: 'tick "This router is an access point", or add another one' })).toBeInViewport();

	// The router in the list
	await page.getByRole('button', { name: 'Add access point' }).click();
	await rows.first().locator('input[type=text]').nth(1).fill('192.168.1.1');
	await page.getByRole('button', { name: 'Save' }).click();
	await expect(alert.filter({ hasText: 'The list "Other access points" contains this router.' })).toBeInViewport();

	// The switch is enough
	await rows.first().getByRole('button', { name: 'Delete' }).click();
	await router.setChecked(true);
	await saveSettings(page);
	await expect(router).toBeChecked();
	await expect(rows).toHaveCount(0);
	await expect(alert).toHaveCount(0);
	expect(errors).toEqual([]);
});

test('settings before the Wi-Fi network exists', async ({ page }) => {
	await page.route('**/ubus/**', async route => {
		const response = await route.fetch();
		const body = await response.json();

		for (const answer of [ body ].flat())
			if (answer.result?.[1]?.networks)
				Object.assign(answer.result[1], { networks: [], automatic: '' });

		await route.fulfill({ response, json: body });
	});
	await resetRouter(page, { settings: { ssid: '', router_is_ap: true } });
	await logInToSettings(page);

	const list = page.locator('#cbi-json-main-ssid_router select');

	await expect(list.locator('option')).toHaveText([ 'Automatic: the network that uses this server' ]);
	await expect(page.locator('#cbi-json-main-ssid_router')).toContainText('You can save without it');
	await page.getByLabel('Session length (hours)').fill('5');
	await saveSettings(page);
	await expect(page.getByLabel('Session length (hours)')).toHaveValue('5');
});

test('a new secret', async ({ page }) => {
	await resetRouter(page, { settings: { enabled: false, secret: '' } });
	await logInToSettings(page);

	const secret = page.locator('#cbi-json-main-secret input');
	const first = await secret.inputValue();

	expect(first).toMatch(/^[A-Za-z0-9_-]{24}$/);
	await page.getByRole('button', { name: 'Generate a new secret' }).click();
	const second = await secret.inputValue();

	expect(second).toMatch(/^[A-Za-z0-9_-]{24}$/);
	expect(second).not.toBe(first);
	await saveSettings(page);
	await expect(secret).toHaveValue(second);
});

test('access points while another field has an error', async ({ page }) => {
	const errors = await logInToSettings(page);
	const rows = page.locator('.cbi-section-table-row');
	const add = page.getByRole('button', { name: 'Add access point' });
	const message = page.locator('.alert-message').filter({ hasText: 'Address or subnet' });

	// A second row only after the first one is filled in, which is explained
	await add.click();
	await expect(rows).toHaveCount(2);
	await expect(message).toHaveCount(0);
	await add.click();
	await expect(message).toBeInViewport();
	await expect(rows).toHaveCount(2);

	// Delete works all the same
	await rows.first().getByRole('button', { name: 'Delete' }).click();
	await expect(rows).toHaveCount(1);
	await rows.first().locator('input[type=text]').nth(1).fill('192.0.2.12');
	await saveSettings(page);
	await expect(rows).toHaveCount(1);
	await expect(page.locator('input[value="192.0.2.12"]')).toBeVisible();
	expect(errors).toEqual([]);
});

test('errors are visible, and reset brings back the saved settings', async ({ page }) => {
	await logInToSettings(page);

	const secret = page.locator('#cbi-json-main-secret input');

	await secret.fill('short');
	await page.getByRole('button', { name: 'Save' }).click();
	await expect(page.locator('.alert-message').filter({ hasText: 'Shared secret' })).toBeInViewport();
	await page.locator('.cbi-section-table-row').first().getByRole('button', { name: 'Delete' }).click();
	await expect(page.locator('.cbi-section-table-row')).toHaveCount(0);
	await Promise.all([ page.waitForEvent('load'), page.getByRole('button', { name: 'Reset' }).click() ]);
	await expect(secret).toHaveValue('Example-Secret-0123456789');
	await expect(page.locator('.cbi-section-table-row')).toHaveCount(1);
});

test('switching the server off is shown to hosts', async ({ page }) => {
	await logInToSettings(page);

	for (const on of [ false, true ]) {
		await openSettings(page);
		await page.locator('#cbi-json-main-enabled input').setChecked(on);
		await saveSettings(page);
		await openGuests(page);
		await expect(page.getByRole('button', { name: 'Add guest' })).toBeEnabled({ enabled: on });
		await expect(page.locator('#peaphole-guests')).toContainText(on ? 'Running' : 'Switched off');
	}
});
