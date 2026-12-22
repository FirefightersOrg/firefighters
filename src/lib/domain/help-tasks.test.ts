import { describe, expect, it } from 'vitest';
import { PERMISSIONS } from '$lib/server/auth/permission-codes';
import { mainNavItems } from '$lib/navigation';
import { HELP_TASKS, helpMedia, helpTasksFor } from './help-tasks';

const ids = (permissions: readonly string[]) => helpTasksFor(permissions).map((task) => task.id);
const nav = (permissions: readonly string[]) =>
	mainNavItems(permissions, '/ayuda').map((item) => item.label);

describe('help tasks', () => {
	it('lists the administrator tasks in work order', () => {
		expect(ids(PERMISSIONS)).toEqual([
			'crear-campana',
			'activar-campana',
			'cargar-bonos',
			'cobradores',
			'entregar-bonos',
			'venta',
			'pagos',
			'rendicion',
			'transferencia',
			'sorteo',
			'padron',
			'ganadores'
		]);
	});

	it('has three to five steps and a permission per task', () => {
		for (const task of HELP_TASKS) {
			expect(task.steps.length, task.id).toBeGreaterThanOrEqual(3);
			expect(task.steps.length, task.id).toBeLessThanOrEqual(5);
			expect([...(task.anyOf ?? []), ...(task.allOf ?? [])].length, task.id).toBeGreaterThan(0);
		}
	});

	it('requires every code of allOf and one of anyOf', () => {
		expect(ids(['payment.create'])).toEqual([]);
		expect(ids(['payment.create', 'settlement.update_open'])).toEqual(['pagos']);
		expect(ids(['draw.freeze_roster'])).toEqual(['padron']);
	});

	it('gives a collector no task and no navigation entry', () => {
		const collector = [
			'campaign.view',
			'bond.view_own',
			'payment.create_own',
			'sale.create_own',
			'movement.claim_own'
		];
		expect(ids(collector)).toEqual([]);
		expect(nav(collector)).not.toContain('Ayuda');
		expect(nav(['campaign.view', 'sale.create'])).toContain('Ayuda');
	});

	it('points to a video and poster only when the files exist', () => {
		expect(helpMedia('venta', [])).toEqual({ video: null, poster: null });
		expect(helpMedia('venta', ['venta.jpg'])).toEqual({ video: null, poster: null });
		expect(helpMedia('venta', ['venta.mp4'])).toEqual({
			video: '/tutorial/venta.mp4',
			poster: null
		});
		expect(helpMedia('venta', ['venta.mp4', 'venta.jpg']).poster).toBe('/tutorial/venta.jpg');
	});
});
