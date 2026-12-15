import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '@playwright/test';
import { apiActiveCampaign, apiBond, apiCollector, rpc } from './api';
import { open, runId } from './helpers';

/**
 * SAN-180. While a manual pata is active its members show the pata's status, never their own
 * stored «Disponible», and a status filter lists the pata alone.
 */
const AXE_TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'];
const MEMBERS = [731, 732, 733];
const FREE = 734;

let campaignId: string;
let collector: string;
let memberId: string;

test.describe.serial('bonds of a manual pata', () => {
	test.beforeAll(async () => {
		test.setTimeout(120_000);
		const run = runId().replace(/\d/g, (d) => 'abcdefghij'[Number(d)]);
		campaignId = await apiActiveCampaign(`E2E pata ${run}`);
		collector = `Cobrador ${run}`;
		const collectorId = await apiCollector(collector);
		const members = [];
		for (const n of MEMBERS) members.push(await apiBond(campaignId, n));
		memberId = members[0];
		await apiBond(campaignId, FREE);
		const pata = await rpc('bond_group_into_pata', {
			p_campaign_id: campaignId,
			p_member_bond_ids: members,
			p_internal_code: null,
			p_barcode: null,
			p_request_id: `e2e-pata-${run}`,
			p_reason: null
		});
		await rpc('bond_deliver', {
			p_campaign_id: campaignId,
			p_collector_id: collectorId,
			p_bond_ids: [pata],
			p_notes: null
		});
	});

	test('each member shows the pata status and who has it', async ({ page }) => {
		await open(page, `/campaigns/${campaignId}/bonds`);
		for (const n of MEMBERS) {
			const row = page.locator('main tbody tr', { hasText: String(n).padStart(4, '0') }).first();
			await expect(row.locator('[data-in-pata-status]')).toHaveText(
				'En pata · Entregado al cobrador'
			);
			await expect(row).toContainText(`Lo tiene ${collector}`);
			await expect(row).not.toContainText('Disponible');
		}
		const results = await new AxeBuilder({ page }).withTags(AXE_TAGS).analyze();
		expect(results.violations).toEqual([]);
	});

	test('a status filter counts the pata once and leaves its members out', async ({ page }) => {
		await open(page, `/campaigns/${campaignId}/bonds?status=available`);
		const rows = page.locator('main tbody tr');
		await expect(rows).toHaveCount(1);
		await expect(rows.first()).toContainText(String(FREE).padStart(4, '0'));
		await open(page, `/campaigns/${campaignId}/bonds?status=delivered_to_collector`);
		await expect(rows).toHaveCount(1);
		await expect(rows.first()).toContainText('Pata agrupada manualmente');
	});

	test('the member record shows the pata status and offers no delivery', async ({ page }) => {
		await open(page, `/campaigns/${campaignId}/bonds/${memberId}`);
		await expect(page.locator('[data-in-pata-status]').first()).toHaveText(
			'En pata · Entregado al cobrador'
		);
		await expect(page.getByRole('link', { name: 'Entregar a un cobrador' })).toHaveCount(0);
	});
});
