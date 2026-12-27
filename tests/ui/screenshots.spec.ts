import { expect, test } from '@playwright/test';
import { HOST, ROOT, addGuest, guestRow, logIn, openGuests, openPhone, openSettings, resetRouter } from './helpers.ts';

// Pictures for the README, only on request: SCREENSHOTS=1 npm run test:ui -- screenshots
test.skip(!process.env.SCREENSHOTS, 'Only on request');

const DIRECTORY = 'docs/images';

test('pictures for the README', async ({ baseURL, browser, page }) => {
	await resetRouter(page);
	await page.setViewportSize({ width: 1000, height: 640 });
	await logIn(page, ROOT);
	await openGuests(page);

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

	await page.screenshot({ path: `${DIRECTORY}/guests.png` });
	await openSettings(page);
	await page.screenshot({ path: `${DIRECTORY}/settings.png`, fullPage: true });

	const phone = await openPhone(browser, baseURL);

	await logIn(phone, HOST);
	await expect(guestRow(phone, 'exampleguest')).toBeVisible();
	await phone.screenshot({ path: `${DIRECTORY}/phone.png` });
	await resetRouter(page);
});
