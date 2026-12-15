/* eslint-disable @typescript-eslint/no-explicit-any */
import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';

const MESSAGE = 'El corte de pago no puede ser posterior a la fecha del sorteo.';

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
