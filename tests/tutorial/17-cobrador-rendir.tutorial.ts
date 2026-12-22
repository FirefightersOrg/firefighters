import { expect, test } from '@playwright/test';
import { openPortal, openTab } from './portal';
import { MOBILE_VIEWPORT, record } from './recorder';

// Continues from 16; changes nothing. The portal only shows what there is to hand in: the
// settlement itself is opened and closed by the office.
test('Qué hay que rendir', async ({ browser }) => {
	await record(
		browser,
		{
			slug: 'cobrador-rendir',
			title: 'Qué hay que rendir',
			role: 'collector',
			viewport: MOBILE_VIEWPORT
		},
		async (t) => {
			const { page } = t;
			await openPortal(t);
			await t.caption('Abajo, «A rendir».');
			await openTab(t, 'A rendir', /\/a-rendir$/);
			await expect(page.locator('[data-cash-total]')).toBeVisible();
			await t.caption('El efectivo cobrado que todavía no se entregó.');
			await t.point(page.locator('[data-cash-total]'));
			await t.pause(2000);
			await t.caption('Y el estado de las transferencias avisadas.');
			await t.point(page.locator('[data-transfer-claims] [data-row]').first());
			await t.pause(2000);
			await t.caption('Para rendir, entregar el efectivo en el cuartel.');
			await t.pause(2000);
		}
	);
});
