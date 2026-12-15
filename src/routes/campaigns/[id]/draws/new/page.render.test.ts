/* eslint-disable @typescript-eslint/no-explicit-any */
import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';

import { CUTOFF_AFTER_DRAW as MESSAGE } from '$lib/domain/draws';

describe('new draw render', () => {
	it('renders all types and cutoff timezone guidance', () => {
		const body = render(Page, {
			props: {
				data: { campaign: { id: 'c', name: 'Campaign', installmentCount: 10 } },
				form: null
			} as any
		}).body;
		expect(body).toContain('Extraordinario por pago total');
		expect(body).toContain('Consuelo');
		expect(body).toContain('UTC−03');
	});
});

describe('new draw render (SAN-183)', () => {
	it('shows the cutoff error on its field and keeps what was typed', () => {
		const { body } = render(Page, {
			props: {
				data: { campaign: { id: 'c', name: 'Campaign', installmentCount: 6 } },
				form: {
					form: 'draw',
					values: {
						drawType: 'monthly',
						name: 'Diciembre',
						drawDate: '2026-12-10',
						paymentCutoffLocal: '2026-12-11T00:00',
						requiredInstallmentNumber: '1'
					},
					errors: { paymentCutoffLocal: [MESSAGE] },
					message: 'Revisar los campos marcados.'
				}
			} as any
		});
		expect(body).toContain(MESSAGE);
		expect(body).toMatch(
			/name="paymentCutoffLocal"[^>]*value="2026-12-11T00:00"|value="2026-12-11T00:00"[^>]*name="paymentCutoffLocal"/
		);
		expect(body).toMatch(/aria-invalid="true"/);
	});
});
