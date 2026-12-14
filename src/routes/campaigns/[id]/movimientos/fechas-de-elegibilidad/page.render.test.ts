import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';

const campaign = { id: 'a0000000-0000-4000-8000-000000000001', name: 'Campaña' };
const change = {
	change_id: 'c1',
	payment_id: 'p1',
	campaign_id: campaign.id,
	bond_numbers: [7],
	number_digits: 4,
	collector_id: 'k1',
	collector_name: 'Ana',
	old_date: '2026-12-02',
	new_date: '2026-12-01',
	reason: 'Registró tarde un cobro del lunes',
	actor_id: 'u1',
	actor_name: 'Tesorería',
	changed_at: '2026-12-03T13:00:00Z'
};
// eslint-disable-next-line @typescript-eslint/no-explicit-any -- SSR fixture
const props = (items: unknown[]): any => ({
	data: { campaign, changes: { items, total: items.length, page: 1, pageSize: 100 } },
	params: {}
});

describe('eligibility date changes report (S1-14)', () => {
	it('lists each change with the bond, the collector, the reason and who did it', () => {
		const html = render(Page, { props: props([change]) }).body;
		expect(html).toContain('Del 02/12/2026 al 01/12/2026');
		expect(html).toContain('0007');
		expect(html).toContain('Lo cobró Ana.');
		expect(html).toContain('Motivo: Registró tarde un cobro del lunes');
		expect(html).toContain('Tesorería');
	});
	it('explains where changes come from when there are none', () => {
		const html = render(Page, { props: props([]) }).body;
		expect(html).toContain('No hay cambios de fecha');
		expect(html).toContain('desde el detalle del');
	});
});
