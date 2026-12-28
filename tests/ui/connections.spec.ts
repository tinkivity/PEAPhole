import { expect, test } from '@playwright/test';
import { HOST, REPORTER, addGuest, guestRow, logIn, logInToGuests, openPhone, refuse, report, resetRouter } from './helpers.ts';

test.beforeEach(({ page }) => resetRouter(page, { more: [ REPORTER ] }));

test('who is online, and the connections of a guest', async ({ baseURL, browser, page }) => {
	// It waits for the page to refresh by itself
	test.setTimeout(60_000);
	const errors = await logInToGuests(page);

	await addGuest(page, 'exampleguest', '1 week');
	await page.locator('.peaphole-card').getByRole('button', { name: 'Close' }).click();

	const row = guestRow(page, 'exampleguest');
	const connections = page.locator('.peaphole-connections');

	await expect(row).toContainText('–');
	await row.getByRole('button', { name: 'Show the connections of exampleguest' }).click();
	await expect(connections).toContainText('No connections since the router started.');
	await connections.getByRole('button', { name: 'Close' }).click();

	// The list changes by itself, and does not take the focus away
	report('STOP, user="exampleguest", session="1", seconds=4000, received=1000, sent=5_000_000');
	report('START, user="exampleguest", session="2", device="<b>x</b>", radio="02-00-00-00-00-00:<i>Example</i>"');
	report('START, user="exampleguest", session="3"');
	const button = row.getByRole('button', { name: 'Show the card of exampleguest' });

	await button.focus();
	await expect(row).toContainText('Online with 2 devices', { timeout: 15_000 });
	await expect(button).toBeFocused();

	await row.getByRole('button', { name: 'Show the connections of exampleguest' }).click();
	await expect(connections.locator('tr')).toHaveCount(4);
	// Texts from devices are not HTML
	await expect(connections).toContainText('<b>x</b>');
	await expect(connections).toContainText('<i>Example</i>');
	const ended = connections.locator('tr').filter({ hasText: '1 h 6 min' });

	await expect(ended).toContainText('b2:db:78:11:fe:76');
	await expect(ended).toContainText('Bedroom');
	await expect(ended).toContainText('Example Guest, 192.168.1.2');
	await expect(ended).toContainText('↓ 4.77 MiB ↑ 1000 B');
	await expect(connections.getByText('Online', { exact: true })).toHaveCount(2);
	await page.keyboard.press('Escape');
	await expect(connections).toBeHidden();

	await row.getByRole('button', { name: 'Remove exampleguest' }).click();
	await expect(page.locator('.modal')).toContainText('exampleguest is online at the moment.');
	await page.locator('.modal').getByRole('button', { name: 'Cancel' }).click();


	// A host sees who is online, but not the connections
	const phone = await openPhone(browser, baseURL);
	const phoneErrors = await logIn(phone, HOST);

	await expect(guestRow(phone, 'exampleguest')).toContainText('Online with 2 devices');
	await expect(phone.getByRole('button', { name: /connections/ })).toHaveCount(0);
	expect(phoneErrors).toEqual([]);

	report('ACCESS_POINT_OFF, session=None, device=None, radio=None');
	await expect(row).toContainText('Last seen', { timeout: 15_000 });
	expect(errors).toEqual([]);
});

test('a guest who cannot be disconnected', async ({ page }) => {
	await logInToGuests(page);
	await addGuest(page, 'exampleguest', '1 week');
	await page.locator('.peaphole-card').getByRole('button', { name: 'Close' }).click();
	// Nothing answers there
	report('START, user="exampleguest"');
	await guestRow(page, 'exampleguest').getByRole('button', { name: 'Remove exampleguest' }).click();
	await page.locator('.modal').getByRole('button', { name: 'Remove' }).click();

	const dialog = page.locator('.modal');

	await expect(dialog).toContainText('exampleguest is removed and cannot log in again.', { timeout: 15_000 });
	await expect(dialog).toContainText('did not confirm that it disconnected the device');
	await dialog.getByRole('button', { name: 'Close' }).click();
	await expect(guestRow(page, 'exampleguest')).toHaveCount(0);
});

test('problems with access points are shown to administrators', async ({ baseURL, browser, page }) => {
	refuse();
	await logInToGuests(page);
	await expect(page.locator('.peaphole-problems')).toContainText('Access point Bedroom (192.168.1.2) uses a different shared secret');

	const phone = await openPhone(browser, baseURL);
	const errors = await logIn(phone, HOST);

	await expect(phone.getByRole('heading', { name: 'Guests' })).toBeVisible();
	await expect(phone.locator('#peaphole-guests')).not.toContainText('shared secret');
	expect(errors).toEqual([]);
	report('START, user="nobody"');
});

test('the connections fit on a phone', async ({ baseURL, browser }) => {
	const page = await openPhone(browser, baseURL);

	await logInToGuests(page);
	await addGuest(page, 'exampleguest', '1 week');
	await page.locator('.peaphole-card').getByRole('button', { name: 'Close' }).click();
	report('START, user="exampleguest"');
	await guestRow(page, 'exampleguest').getByRole('button', { name: 'Show the connections of exampleguest' }).click();

	const dialog = page.locator('.peaphole-connections');

	await expect(dialog).toContainText('Online');
	expect(await dialog.evaluate(element => element.scrollWidth <= element.clientWidth)).toBe(true);
	const box = await dialog.boundingBox();
	expect(box && box.x >= 0 && box.x + box.width <= (page.viewportSize()?.width ?? 0)).toBe(true);
});
