import { defineConfig, devices } from '@playwright/test';

// The router from tests/vm.sh, set up by tests/prepare_ui.py
const port = process.env.VM_PORT ?? '21000';

export default defineConfig({
	testDir: 'tests/ui',
	outputDir: 'build/test-results',
	// All tests change the same router
	workers: 1,
	timeout: 30_000,
	expect: { timeout: 7_000 },
	reporter: 'list',
	use: {
		// Shows what happened. Not on a computer with emulation, as it slows the tests down
		trace: process.env.CI ? 'retain-on-failure' : 'off',
		actionTimeout: 7_000,
		navigationTimeout: 15_000,
		...devices['Desktop Safari'],
		baseURL: `http://127.0.0.1:${port}`,
		locale: 'en-US',
		timezoneId: 'Europe/Berlin'
	}
});
