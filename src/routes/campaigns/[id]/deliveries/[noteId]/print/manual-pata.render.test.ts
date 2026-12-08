import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import type { Campaign } from '$lib/domain/campaigns';
import type { DeliveryNote } from '$lib/domain/deliveries';
import type { DeliveryNoteBond } from '$lib/server/repositories/deliveries';
import { buildPrintableDeliveryNote } from '$lib/server/documents/delivery-note';
import Page from './+page@.svelte';

// SAN-185 (from the #205 review): the printed sheet, not only the builder, shows every leg of a pata
// grouped by hand, in both copies.
const campaign: Campaign = {
	id: 'c',
	name: 'Bono 2027',
	status: 'active',
	startsAt: null,
	endsAt: null,
	simpleBondValue: '60000.00',
	installmentCount: 10,
	installmentValue: '6000.00',
	numberDigits: 4,
	maxNumber: 9999,
	associatedNumberOffset: 4871,
	associatedNumberMode: 'linear',
	overflowPolicy: 'reject',
	barcodeMode: 'base_number',
	barcodePattern: null,
	createdBy: null,
	createdAt: '2026-11-18T00:00:00Z',
	updatedAt: '2026-11-18T00:00:00Z'
};

const note: DeliveryNote = {
	id: 'n',
	campaignId: 'c',
	noteNumber: 9,
	collectorId: 'col',
	collectorName: 'Ana Pérez',
	status: 'issued',
	reason: 'delivery',
	issuedAt: '2026-11-18T15:30:00Z',
	createdBy: 'u',
	createdByName: 'Operator One',
	notes: null,
	bondCount: 1
};

const leg = (base: number): DeliveryNoteBond => ({
	id: `b${base}`,
	kind: 'simple',
	commercialUnitCount: 1,
	barcode: null,
	numbers: [
		{ id: `n${base}`, value: base, kind: 'base', sourceBaseNumberId: null, barcode: null },
		{
			id: `a${base}`,
			value: base + 4871,
			kind: 'associated',
			sourceBaseNumberId: `n${base}`,
			barcode: null
		}
	],
	members: []
});

describe('printable delivery note with a manual pata', () => {
	it('prints the numbers of every leg in both copies', () => {
		const manualPata: DeliveryNoteBond = {
			id: 'pata',
			kind: 'pata',
			commercialUnitCount: 2,
			barcode: null,
			// A manual pata owns no numbers: they come from its legs.
			numbers: [],
			members: [leg(201), leg(200)]
		};
		const document = buildPrintableDeliveryNote(campaign, note, [manualPata], 'Bomberos Test');
		// eslint-disable-next-line @typescript-eslint/no-explicit-any -- minimal PageProps for SSR
		const body = render(Page, { props: { data: { document }, params: {} } as any }).body;

		for (const pair of ['0200 / 5071', '0201 / 5072']) {
			expect(body.split(pair).length - 1, pair).toBe(2);
		}
		// Sorted by base number in each copy, and the pata counts its two units.
		expect(body.indexOf('0200 / 5071')).toBeLessThan(body.indexOf('0201 / 5072'));
		expect(document).toMatchObject({ bondCount: 1, unitCount: 2 });
	});
});
