import { expect, test } from '@playwright/test';
import { HOST, ROOT, addGuest, guestRow, logIn, openGuests, openPhone, resetRouter } from './helpers.ts';

test.beforeEach(({ page }) => resetRouter(page));

test('a guest from adding to removing', async ({ page }) => {
	const errors = await logIn(page, ROOT);

	await openGuests(page);
	await addGuest(page, 'exampleguest', '1 week', '<b>Example</b> note');

	const card = page.locator('.peaphole-card');

	await expect(card).toContainText('Example Guest');
	await expect(card).toContainText('exampleguest');
	await expect(card).toContainText('radius.example.org');
	await expect(card).toContainText(/([0-9A-F]{2} ){31}[0-9A-F]{2}/);
	const password = await card.locator('.peaphole-login').nth(1).innerText();
	expect(password).toMatch(/^[a-z]+(-[a-z]+){4}$/);
	await card.getByRole('button', { name: 'Close' }).click();

	const row = guestRow(page, 'exampleguest');

	await expect(row).toContainText('Active');
	// A note is text, not HTML
	await expect(row).toContainText('<b>Example</b> note');
	expect(await page.content()).not.toContain(password);

	await row.getByRole('button', { name: 'Show the card of exampleguest' }).click();
	await expect(card.locator('.peaphole-login').nth(1)).toHaveText(password);
	await card.getByRole('button', { name: 'Close' }).click();

	await row.getByRole('button', { name: 'Change the end date of exampleguest' }).click();
	await page.getByLabel('New last day').fill(new Date().toLocaleDateString('sv', { timeZone: 'Europe/Berlin' }));
	await page.getByRole('button', { name: 'Save' }).click();
	await expect(row).toContainText('Expires today');
	await expect(row).toContainText('11:59 PM');

	await row.getByRole('button', { name: 'Remove exampleguest' }).click();
	await expect(page.locator('.modal')).toContainText('can stay connected');
	await page.locator('.modal').getByRole('button', { name: 'Cancel' }).click();
	await expect(row).toBeVisible();
	await row.getByRole('button', { name: 'Remove exampleguest' }).click();
	await page.locator('.modal').getByRole('button', { name: 'Remove' }).click();
	await expect(row).toHaveCount(0);
	expect(errors).toEqual([]);
});

test('bad input is explained and nothing is added', async ({ page }) => {
	await logIn(page, ROOT);
	await openGuests(page);
	await page.getByRole('button', { name: 'Add guest' }).click();

	const dialog = page.locator('.modal');

	await dialog.getByLabel('User name').fill('Example Guest');
	await dialog.getByRole('button', { name: 'Add guest' }).click();
	await expect(dialog.getByRole('alert')).toContainText('lowercase letters');

	await dialog.getByLabel('User name').fill('late');
	await dialog.getByLabel('Valid for').selectOption({ label: 'Until a date' });
	await dialog.getByLabel('Last day').fill('2099-01-01');
	await dialog.getByRole('button', { name: 'Add guest' }).click();
	await expect(dialog.getByRole('alert')).toContainText('maximum validity');
	await dialog.getByRole('button', { name: 'Cancel' }).click();
	await expect(page.getByText('There are no guests yet.')).toBeVisible();
});

test('the printed page contains only the card', async ({ page }) => {
	await logIn(page, ROOT);
	await openGuests(page);
	await addGuest(page, 'printed', '1 day');
	await page.emulateMedia({ media: 'print' });
	await expect(page.locator('.peaphole-card dl')).toBeVisible();
	await expect(page.locator('header')).toBeHidden();
	await expect(page.locator('#peaphole-guests')).toBeHidden();
	await expect(page.getByText('Print', { exact: true })).toBeHidden();
});

test('a host sees only the guests, on a phone', async ({ baseURL, browser }) => {
	const page = await openPhone(browser, baseURL);
	const errors = await logIn(page, HOST);

	// The first page after the login
	await expect(page.getByRole('heading', { name: 'Guests' })).toBeVisible();
	await expect(page.locator('header')).not.toContainText(/System|Network|Status/);
	await expect(page.getByRole('link', { name: 'Settings' })).toHaveCount(0);

	await addGuest(page, 'host.guest', '1 day', 'Example note');
	await page.locator('.peaphole-card').getByRole('button', { name: 'Close' }).click();
	await expect(guestRow(page, 'host.guest')).toBeVisible();

	// Everything fits on the screen, without scrolling to the side
	const width = page.viewportSize()?.width ?? 0;

	for (const button of await page.locator('#peaphole-guests button').all()) {
		const box = await button.boundingBox();

		expect(box && box.x >= 0 && box.x + box.width <= width, await button.innerText()).toBe(true);
	}

	await guestRow(page, 'host.guest').getByRole('button', { name: 'Remove host.guest' }).click();
	await page.locator('.modal').getByRole('button', { name: 'Remove' }).click();
	await expect(guestRow(page, 'host.guest')).toHaveCount(0);
	expect(errors).toEqual([]);

	for (const path of [ 'admin/services/peaphole/settings', 'admin/system/system', 'admin/status/overview' ]) {
		const response = await page.goto(`/cgi-bin/luci/${path}`);
		expect(response?.status(), path).toBe(403);
	}

	await page.goto('/cgi-bin/luci/admin/services/peaphole/guests');
	await page.getByRole('link', { name: 'Log out' }).click();
	await expect(page.locator('input[name=luci_password]')).toBeVisible();
	await page.goto('/cgi-bin/luci/admin/services/peaphole/guests');
	await expect(page.locator('input[name=luci_password]')).toBeVisible();
});
