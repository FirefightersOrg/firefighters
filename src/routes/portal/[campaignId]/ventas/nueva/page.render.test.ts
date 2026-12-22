import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';
const data = {
	campaign: { id: 'a0000000-0000-0000-0000-000000000001', name: 'Campaña', installmentCount: 2 },
	bond: { id: 'b', baseNumbers: ['0001'], totalValue: '200.00' },
	buyers: [],
	search: '',
	page: 1,
	today: '2026-11-30',
	requestKey: 'key'
};
// eslint-disable-next-line @typescript-eslint/no-explicit-any -- SSR fixture
const props = (form: unknown = null): any => ({ data, form, params: {} });
describe('portal submit rendering', () => {
	it('explains pending reservation, no edits, initial collection and required dates', () => {
		const html = render(Page, { props: props() }).body;
		for (const text of [
			'Registrar venta',
			'Pendiente de confirmación',
			'bono queda reservado',
			'solo el personal puede corregirla',
			'primer vencimiento',
			'Enviar venta'
		])
			expect(html.toLowerCase()).toContain(text.toLowerCase());
		expect(html).toContain('type="date"');
		expect(html).toContain('name="collectInitial"');
	});
	it('renders new buyer and duplicate warning without blocking continuation', () => {
		const html = render(Page, {
			props: props({
				values: { buyerMode: 'new', firstName: 'Ana', lastName: 'Pérez', phone: '1234' },
				duplicate: true,
				message: 'Ya existe otro comprador.'
			})
		}).body;
		// SAN-200: first and last name are separate fields, like the office buyer form.
		expect(html).toContain('name="firstName"');
		expect(html).toContain('value="Ana"');
		expect(html).toContain('name="lastName"');
		expect(html).toContain('value="Pérez"');
		expect(html).toContain('Apellido');
		expect(html).toContain('name="phone"');
		expect(html).toContain('name="address"');
		expect(html).toContain('name="document"');
		expect(html).toContain('Continuar con comprador nuevo');
		expect(html).toContain('Ya existe otro comprador.');
	});
});
