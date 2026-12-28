import { expect, test } from '@playwright/test';
import { logInToSettings, openGuests, openSettings, resetRouter, saveSettings } from './helpers.ts';

test.beforeEach(({ page }) => resetRouter(page));

test('settings are saved, and refused ones are explained', async ({ page }) => {
	const errors = await logInToSettings(page);
	await expect(page.locator('input[value="192.0.2.10"]')).toBeVisible();
	expect(await page.content()).not.toContain('Example-Secret');

	// Refused by the router
	await page.getByLabel('CA certificate').fill('/etc/peaphole/other-ca.pem');
	await page.getByRole('button', { name: 'Save' }).click();
	await expect(page.locator('.alert-message')).toContainText('not issued by this CA');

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
	await expect(list.locator('option')).toHaveText([ 'Not chosen', 'Example Guest', 'Example Elsewhere (not found on this router)' ]);
	await list.selectOption('Example Guest');
	await page.getByLabel('Name of this access point').fill('Hall');

	await page.locator('.cbi-section-table-row').getByRole('button', { name: 'Delete' }).click();

	await saveSettings(page);
	await expect(router).toBeChecked();
	await expect(list).toHaveValue('Example Guest');
	await expect(page.getByLabel('Name of this access point')).toHaveValue('Hall');

	// The guest server does not need the name, but the cards do
	await list.selectOption({ label: 'Not chosen' });
	await saveSettings(page);
	await openGuests(page);
	await expect(page.locator('#peaphole-guests')).toContainText('The cards do not show the name of the Wi-Fi network yet.');
	await expect(page.locator('#peaphole-guests')).toContainText('Running');
	expect(errors).toEqual([]);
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
