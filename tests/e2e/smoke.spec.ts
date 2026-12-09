import { expect, test } from '@playwright/test';
import { ANONYMOUS } from './auth-state';
import { login } from './helpers';

// Signs in through the UI itself, so it starts without the saved admin session.
test.use({ storageState: ANONYMOUS });

test('admin signs in and reaches the campaigns list', async ({ page }) => {
	await login(page);
	await page.goto('/campaigns');
	await expect(page.getByRole('heading', { name: 'Campañas', level: 1 })).toBeVisible();
});

test('the Supabase session cookie is httpOnly and hidden from page JavaScript (SAN-198)', async ({
	page
}) => {
	await login(page);
	await page.goto('/campaigns');
	const cookies = (await page.context().cookies()).filter((c) => /^sb-.+-auth-token/.test(c.name));
	expect(cookies.length).toBeGreaterThan(0);
	for (const c of cookies) {
		expect(c.httpOnly).toBe(true);
		expect(c.sameSite).toBe('Lax');
	}
	expect(await page.evaluate(() => document.cookie)).not.toMatch(/sb-/);
});
