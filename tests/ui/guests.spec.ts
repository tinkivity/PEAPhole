import { expect, test } from '@playwright/test';
import { HOST, ROOT, addGuest, guestRow, logIn, logInToGuests, openGuests, openPhone, resetRouter } from './helpers.ts';

test.beforeEach(({ page }) => resetRouter(page));

// A request may still be on its way at the end of a test
test.afterEach(({ page }) => page.unrouteAll({ behavior: 'ignoreErrors' }));

test('a guest from adding to removing', async ({ page }) => {
	const errors = await logInToGuests(page);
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

	await row.getByRole('button', { name: 'Card: exampleguest' }).click();
	await expect(card.locator('.peaphole-login').nth(1)).toHaveText(password);
	await card.getByRole('button', { name: 'Close' }).click();

	await row.getByRole('button', { name: 'Extend: exampleguest' }).click();
	await page.getByLabel('New last day').fill(new Date().toLocaleDateString('sv', { timeZone: 'Europe/Berlin' }));
	await page.getByRole('button', { name: 'Save' }).click();
	await expect(row).toContainText('Expires today');
	await expect(row).toContainText('11:59 PM');

	await row.getByRole('button', { name: 'Remove: exampleguest' }).click();
	await expect(page.locator('.modal')).toContainText('cannot log in again');
	await page.locator('.modal').getByRole('button', { name: 'Cancel' }).click();
	await expect(row).toBeVisible();
	await row.getByRole('button', { name: 'Remove: exampleguest' }).click();
	await page.locator('.modal').getByRole('button', { name: 'Remove', exact: true }).click();
	await expect(row).toHaveCount(0);
	expect(errors).toEqual([]);
});

test('bad input is explained and nothing is added', async ({ page }) => {
	await logInToGuests(page);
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

test('the choices for the validity', async ({ page }) => {
	await logInToGuests(page);
	await page.getByRole('button', { name: 'Add guest' }).click();
	await expect(page.getByLabel('Valid for').locator('option')).toHaveText([ '1 hour', '1 day', '1 week', '1 month', 'Until a date' ]);
	await expect(page.getByLabel('Valid for').locator('option:checked')).toHaveText('1 week');
	await page.locator('.modal').getByRole('button', { name: 'Cancel' }).click();

	for (const [ name, validity, hours ] of [ [ 'short', '1 hour', 1 ], [ 'long', '1 month', 30 * 24 ] ] as const) {
		await addGuest(page, name, validity);
		await page.locator('.peaphole-card').getByRole('button', { name: 'Close' }).click();

		const end = new Date(Date.now() + hours * 3_600_000);
		const dates = [ end, new Date(end.getTime() - 60_000) ].map(date => date.toLocaleString('en-US', {
			timeZone: 'Europe/Berlin', year: 'numeric', month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit'
		}));

		expect(dates).toContain(await guestRow(page, name).locator('td').nth(1).innerText());
	}
});

test('extending does not suggest an earlier date', async ({ page }) => {
	const errors = await logInToGuests(page);

	await addGuest(page, 'exampleguest', '1 month');
	await page.locator('.peaphole-card').getByRole('button', { name: 'Close' }).click();
	await guestRow(page, 'exampleguest').getByRole('button', { name: 'Extend: exampleguest' }).click();

	const date = page.getByLabel('New last day');
	const day = (days: number) => new Date(Date.now() + days * 86_400_000).toLocaleDateString('sv', { timeZone: 'Europe/Berlin' });
	const hint = page.locator('.modal').getByRole('status');

	await expect(date).toHaveValue(day(30));
	await expect(hint).toBeEmpty();
	await date.fill(day(2));
	await expect(hint).toContainText('ends the access earlier');
	await date.fill(day(40));
	await expect(hint).toBeEmpty();
	expect(errors).toEqual([]);
});

test('an open page follows changes', async ({ context, page }) => {
	// It waits for the page to refresh by itself
	test.setTimeout(60_000);
	await page.clock.install();

	const errors = await logInToGuests(page);

	// Names that JavaScript objects have already
	for (const name of [ 'constructor', '__proto__' ]) {
		await addGuest(page, name, '1 hour');
		await page.locator('.peaphole-card').getByRole('button', { name: 'Close' }).click();
	}

	await page.locator('h2').click();

	const other = await context.newPage();

	await openGuests(other);
	await addGuest(other, 'another', '1 day');
	await expect(guestRow(page, 'another')).toBeVisible({ timeout: 15_000 });
	await other.close();

	await expect(guestRow(page, 'constructor')).toContainText(/Active|Expires today/);
	await page.clock.fastForward('01:00:05');
	await expect(guestRow(page, 'constructor')).toContainText('Expired', { timeout: 15_000 });
	await expect(guestRow(page, 'another')).toContainText(/Active|Expires today/);
	expect(errors).toEqual([]);
});

test('an error of the router is not shown as an empty list', async ({ page }) => {
	await page.route('**/ubus/**', async route => {
		const response = await route.fetch();
		const body = await response.json();

		for (const answer of [ body ].flat())
			if (answer.result?.[1]?.guests)
				answer.result[1] = { error: 'internal', message: 'Cannot get the lock' };

		await route.fulfill({ response, json: body });
	});
	await logIn(page, ROOT);
	await page.goto('/cgi-bin/luci/admin/services/peaphole/guests');
	await expect(page.getByText('An administrator finds the reason in the system log.').first()).toBeVisible();
	await expect(page.getByText('There are no guests yet.')).toHaveCount(0);
});

test('the printed page contains only the card', async ({ page }) => {
	await logInToGuests(page);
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

	await guestRow(page, 'host.guest').getByRole('button', { name: 'Remove: host.guest' }).click();
	await page.locator('.modal').getByRole('button', { name: 'Remove', exact: true }).click();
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
