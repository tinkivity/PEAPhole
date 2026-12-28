import { expect, test } from '@playwright/test';
import type { Page } from '@playwright/test';
import { HOST, addGuest, guestRow, logIn, logInToGuests, openPhone, openSettings, resetRouter } from './helpers.ts';

// Pictures for the README, only on request: SCREENSHOTS=1 npm run test:ui -- screenshots
test.skip(!process.env.SCREENSHOTS, 'Only on request');

const DIRECTORY = 'docs/images';

interface Answer {
	result?: [ number, { guests?: { name: string; online: number; last_seen: number }[]; reports?: boolean; connections?: object[] } ];
}

// Real connections would show addresses of the test machine
async function useExampleConnections(page: Page): Promise<void> {
	const now = Math.floor(Date.now() / 1000);
	const common = { kind: 'session', device: '02:00:00:00:53:01', device_name: 'Example-iPhone', ap: '192.168.1.1', ap_name: 'Office', router: true,
		network: 'Example Guest', reason: '', count: 1 };

	await page.route('**/ubus/**', async route => {
		const response = await route.fetch();
		const body = await response.json() as Answer | Answer[];

		for (const answer of [ body ].flat()) {
			const data = answer.result?.[1];

			if (data?.guests) {
				data.reports = true;
				for (const guest of data.guests)
					Object.assign(guest, (guest.name == 'exampleguest') ? { online: 1, last_seen: now } : { online: 0, last_seen: now - 9000 });
			}

			if (data?.connections)
				data.connections = [
					{ ...common, start: now - 4980, end: 0, downloaded: '734003200', uploaded: '41943040' },
					{ ...common, start: now - 5040, end: now - 5030, kind: 'refused', reason: 'password', count: 2 },
					{ ...common, start: now - 86400, end: now - 75600, downloaded: '1288490188', uploaded: '94371840' }
				];
		}

		await route.fulfill({ response, json: body });
	});
}

// A request may still be on its way at the end of a test
test.afterEach(({ page }) => page.unrouteAll({ behavior: 'ignoreErrors' }));

test('pictures for the README', async ({ baseURL, browser, page }) => {
	// The simplest case: only this router sends out the guest Wi-Fi
	await resetRouter(page, { settings: { router_is_ap: true, router_name: 'Office', aps: [] } });
	await page.setViewportSize({ width: 1000, height: 640 });
	await logInToGuests(page);

	for (const [ name, validity, note ] of [
		[ 'example.neighbor', '1 day', '' ],
		[ 'exampleguest', '1 week', 'Room 2' ]
	]) {
		await addGuest(page, name, validity, note);

		if (name == 'exampleguest')
			await page.locator('.modal').screenshot({ path: `${DIRECTORY}/card.png` });

		await page.locator('.peaphole-card').getByRole('button', { name: 'Close' }).click();
		await expect(guestRow(page, name)).toBeVisible();
	}

	await useExampleConnections(page);
	await expect(guestRow(page, 'exampleguest')).toContainText('Online', { timeout: 15_000 });
	await page.screenshot({ path: `${DIRECTORY}/guests.png` });
	await guestRow(page, 'exampleguest').getByRole('button', { name: 'History: exampleguest' }).click();
	await expect(page.locator('.peaphole-connections')).toContainText('Example-iPhone');
	// It fades in
	await page.waitForTimeout(500);
	await page.locator('.modal').screenshot({ path: `${DIRECTORY}/history.png` });
	await page.locator('.modal').getByRole('button', { name: 'Close' }).click();
	await openSettings(page);
	await page.screenshot({ path: `${DIRECTORY}/settings.png`, fullPage: true });

	const phone = await openPhone(browser, baseURL);

	await useExampleConnections(phone);

	await logIn(phone, HOST);
	await expect(guestRow(phone, 'exampleguest')).toBeVisible();
	await phone.screenshot({ path: `${DIRECTORY}/phone.png` });
	await resetRouter(page);
});
