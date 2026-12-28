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
	await row.locator('input[type=text]').first().fill('192.0.2.11');
	await row.locator('input[type=password]').fill('Another-Secret-0123456789');
	await saveSettings(page);
	await expect(page.getByLabel('Session length (hours)')).toHaveValue('4');
	await expect(page.locator('.cbi-section-table-row')).toHaveCount(2);

	// Remove the first one and add another: no mix-up of the secrets
	await page.locator('.cbi-section-table-row').first().getByRole('button', { name: 'Delete' }).click();
	await expect(page.locator('.cbi-section-table-row')).toHaveCount(1);
	await page.getByRole('button', { name: 'Add access point' }).click();
	await expect(page.locator('.cbi-section-table-row')).toHaveCount(2);
	await row.locator('input[type=text]').first().fill('192.0.2.10');
	await row.locator('input[type=password]').fill('Example-Secret-0123456789');
	await page.getByLabel('Session length (hours)').fill('8');
	await saveSettings(page);
	await expect(page.locator('.cbi-section-table-row')).toHaveCount(2);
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
